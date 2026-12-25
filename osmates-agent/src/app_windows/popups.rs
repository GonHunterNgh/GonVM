// What a XAML popup draws, which only UI Automation tells: its window has no region, and DWM frames all of it. On a
// thread of its own, so a program that hangs holds back neither the list nor the helper's other work.

use std::collections::HashMap;
use std::ffi::c_void;
use std::sync::mpsc::{Receiver, Sender, channel};
use std::time::{Duration, Instant};

use windows::Win32::Foundation::HWND;
use windows::Win32::System::Com::{CLSCTX_INPROC_SERVER, CoCreateInstance};
use windows::Win32::UI::Accessibility::{
    CUIAutomation8, IUIAutomation2, IUIAutomationCacheRequest, IUIAutomationElement,
    IUIAutomationTreeWalker, UIA_BoundingRectanglePropertyId, UIA_ClassNamePropertyId,
};

use super::Frame;
use crate::accessibility::windows::Apartment;

// A read takes about 10 ms.
const WAIT: Duration = Duration::from_millis(100);
const TIMEOUT_MS: u32 = 500;
const POPUP_CLASS: &str = "Popup";
// The popup's element is the window's grandchild, and it holds one or two parts.
const MAX_DEPTH: usize = 4;
const MAX_PARTS: usize = 8;

type Contents = HashMap<u64, Frame>;
type Known = HashMap<u64, (Frame, Frame)>;

pub struct PopupReader {
    asked: Sender<(u64, Vec<(u64, Frame)>)>,
    answers: Receiver<(u64, Known)>,
    request: u64,
    known: Known,
}

impl PopupReader {
    // `late` runs once an answer comes that a list did not wait for.
    pub fn start(late: impl Fn() + Send + 'static) -> PopupReader {
        let (asked, requests) = channel::<(u64, Vec<(u64, Frame)>)>();
        let (send, answers) = channel();
        std::thread::spawn(move || {
            let Ok(reader) = Reader::new() else {
                eprintln!("osmates-agent: popup reader could not start UI Automation");
                return;
            };
            let mut pending: Option<(u64, Vec<(u64, Frame)>)> = None;
            loop {
                let first = match pending.take() {
                    Some(req) => req,
                    None => match requests.recv() {
                        Ok(req) => req,
                        Err(_) => return,
                    },
                };
                // Only the latest request matters; drop superseded ones so a stalled UIA thread cannot queue endlessly.
                let (request, windows) = std::iter::from_fn(|| requests.try_recv().ok())
                    .last()
                    .unwrap_or(first);
                let started = Instant::now();
                let contents = windows
                    .into_iter()
                    .filter_map(|(window, outer)| Some((window, (outer, reader.content(window)?))))
                    .collect();
                if send.send((request, contents)).is_err() {
                    return;
                }
                if let Ok(newer) = requests.try_recv() {
                    pending = Some(newer);
                } else if started.elapsed() >= WAIT {
                    late();
                }
            }
        });
        PopupReader {
            asked,
            answers,
            request: 0,
            known: Known::new(),
        }
    }

    // A popup keeps what it drew last while it closes (if its window bounds are unchanged),
    // as its elements go before its window does.
    pub fn contents(&mut self, windows: &[(u64, Frame)]) -> Contents {
        self.known
            .retain(|window, (outer, _)| windows.iter().any(|(h, o)| h == window && o == outer));
        self.request += 1;
        if self.asked.send((self.request, windows.to_vec())).is_ok() {
            let until = Instant::now() + WAIT;
            while let Ok((request, contents)) = self
                .answers
                .recv_timeout(until.saturating_duration_since(Instant::now()))
            {
                self.known.extend(contents.into_iter().filter(|(window, (outer, _))| {
                    windows.iter().any(|(h, o)| h == window && o == outer)
                }));
                if request == self.request {
                    break;
                }
            }
        }
        self.known
            .iter()
            .map(|(window, (_, content))| (*window, *content))
            .collect()
    }
}

struct Reader {
    automation: IUIAutomation2,
    walker: IUIAutomationTreeWalker,
    cache: IUIAutomationCacheRequest,
    // Last, so the COM objects above are released before the thread leaves the MTA.
    _apartment: Apartment,
}

impl Reader {
    fn new() -> windows::core::Result<Reader> {
        let apartment = Apartment::enter()?;
        // SAFETY: the thread is in the MTA until `apartment` drops, after these objects.
        unsafe {
            let automation: IUIAutomation2 =
                CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER)?;
            automation.SetConnectionTimeout(TIMEOUT_MS)?;
            automation.SetTransactionTimeout(TIMEOUT_MS)?;
            let cache = automation.CreateCacheRequest()?;
            cache.AddProperty(UIA_ClassNamePropertyId)?;
            cache.AddProperty(UIA_BoundingRectanglePropertyId)?;
            let walker = automation.RawViewWalker()?;
            Ok(Reader {
                automation,
                walker,
                cache,
                _apartment: apartment,
            })
        }
    }

    // The rectangle around the parts of the window's popup.
    fn content(&self, window: u64) -> Option<Frame> {
        // SAFETY: the client, the walker and the cache request are valid; a gone window or element fails its call.
        unsafe {
            let mut element = self
                .automation
                .ElementFromHandleBuildCache(HWND(window as *mut c_void), &self.cache)
                .ok()?;
            for _ in 0..MAX_DEPTH {
                element = self
                    .walker
                    .GetFirstChildElementBuildCache(&element, &self.cache)
                    .ok()?;
                if element.CachedClassName().ok()? == POPUP_CLASS {
                    return self.parts(&element);
                }
            }
            None
        }
    }

    // SAFETY: as `content` calls it, with an element of this client.
    unsafe fn parts(&self, popup: &IUIAutomationElement) -> Option<Frame> {
        let mut around: Option<Frame> = None;
        // SAFETY: as above.
        let mut next = unsafe {
            self.walker
                .GetFirstChildElementBuildCache(popup, &self.cache)
        }
        .ok();
        for _ in 0..MAX_PARTS {
            let Some(part) = next else { break };
            // SAFETY: as above.
            let rect = unsafe { part.CachedBoundingRectangle() }.ok()?;
            let frame = Frame {
                left: rect.left,
                top: rect.top,
                right: rect.right,
                bottom: rect.bottom,
            };
            if !frame.is_empty() {
                around = Some(around.map_or(frame, |around| around.union(&frame)));
            }
            // SAFETY: as above.
            next = unsafe {
                self.walker
                    .GetNextSiblingElementBuildCache(&part, &self.cache)
            }
            .ok();
        }
        around
    }
}
