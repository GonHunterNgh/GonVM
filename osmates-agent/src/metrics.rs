use std::collections::HashMap;
#[cfg(target_os = "macos")]
use std::collections::HashSet;
use std::io;
#[cfg(any(target_os = "macos", windows))]
use std::ptr;
use std::sync::Mutex;
#[cfg(any(target_os = "macos", windows))]
use std::sync::OnceLock;
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::protocol::RpcError;

const MAX_PROCESSES: usize = 10;
const INITIAL_SAMPLE_WAIT: Duration = Duration::from_millis(100);

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Metrics {
    pub cpu_percent: Option<f64>,
    pub memory_total_bytes: u64,
    pub memory_available_bytes: u64,
    pub disk_total_bytes: u64,
    pub disk_free_bytes: u64,
    pub processes: Vec<ProcessMetric>,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProcessMetric {
    pub pid: u32,
    pub name: String,
    pub memory_bytes: u64,
    pub cpu_percent: Option<f64>,
}

#[derive(Debug, Clone, Copy)]
enum ProcCpuBasis {
    #[cfg_attr(target_os = "macos", allow(dead_code))]
    SystemTicks,
    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    WallNs(u64),
}

type RawProcess = (u32, String, u64, Option<u64>, u64);

struct RawSample {
    cpu_busy: u64,
    cpu_total: u64,
    basis: ProcCpuBasis,
    memory_total_bytes: u64,
    memory_available_bytes: u64,
    disk_total_bytes: u64,
    disk_free_bytes: u64,
    processes: Vec<RawProcess>,
    sampled_at: Instant,
}

struct SampleState {
    cpu_busy: u64,
    cpu_total: u64,
    percent: Option<f64>,
    // Maps PID -> (process start_tag, raw cumulative CPU counter).
    processes: HashMap<u32, (u64, u64)>,
    // Maps PID -> (process start_tag, last computed CPU percent).
    process_percents: HashMap<u32, (u64, f64)>,
    sampled_at: Instant,
}

static PREVIOUS_SAMPLE: Mutex<Option<SampleState>> = Mutex::new(None);

pub fn read() -> Result<Metrics, RpcError> {
    let has_previous = PREVIOUS_SAMPLE
        .lock()
        .expect("the metrics lock is never poisoned")
        .is_some();

    let (local_first, curr) = if has_previous {
        (
            None,
            sample().map_err(|error| RpcError::system("cannot read guest metrics", &error))?,
        )
    } else {
        let first =
            sample().map_err(|error| RpcError::system("cannot read guest metrics", &error))?;
        let first_state = SampleState {
            cpu_busy: first.cpu_busy,
            cpu_total: first.cpu_total,
            percent: None,
            processes: first
                .processes
                .iter()
                .filter_map(|(pid, _, _, cpu, start_tag)| {
                    cpu.map(|value| (*pid, (*start_tag, value)))
                })
                .collect(),
            process_percents: HashMap::new(),
            sampled_at: first.sampled_at,
        };
        std::thread::sleep(INITIAL_SAMPLE_WAIT);
        let second =
            sample().map_err(|error| RpcError::system("cannot read guest metrics", &error))?;
        (Some(first_state), second)
    };

    let mut guard = PREVIOUS_SAMPLE
        .lock()
        .expect("the metrics lock is never poisoned");
    let baseline = guard.as_ref().or(local_first.as_ref());
    let (cpu_percent, processes) = build_from_samples(baseline, &curr);
    // Update baseline whenever no anchor exists or a newer sample's CPU counters moved (including 32-bit wrap-around on macOS).
    if guard
        .as_ref()
        .is_none_or(|prev| curr.sampled_at >= prev.sampled_at && curr.cpu_total != prev.cpu_total)
    {
        let start_by_pid: HashMap<u32, u64> = curr
            .processes
            .iter()
            .map(|(pid, _, _, _, start_tag)| (*pid, *start_tag))
            .collect();
        let process_percents = processes
            .iter()
            .filter_map(|process| {
                let pct = process.cpu_percent?;
                let start_tag = start_by_pid.get(&process.pid).copied().unwrap_or(0);
                Some((process.pid, (start_tag, pct)))
            })
            .collect();
        *guard = Some(SampleState {
            cpu_busy: curr.cpu_busy,
            cpu_total: curr.cpu_total,
            percent: cpu_percent,
            processes: curr
                .processes
                .iter()
                .filter_map(|(pid, _, _, cpu, start_tag)| {
                    cpu.map(|value| (*pid, (*start_tag, value)))
                })
                .collect(),
            process_percents,
            sampled_at: curr.sampled_at,
        });
    }

    Ok(Metrics {
        cpu_percent,
        memory_total_bytes: curr.memory_total_bytes,
        memory_available_bytes: curr.memory_available_bytes,
        disk_total_bytes: curr.disk_total_bytes,
        disk_free_bytes: curr.disk_free_bytes,
        processes,
    })
}

fn build_from_samples(
    prev: Option<&SampleState>,
    curr: &RawSample,
) -> (Option<f64>, Vec<ProcessMetric>) {
    let Some(prev) = prev else {
        let processes = top_processes(
            curr.processes
                .iter()
                .map(|(pid, name, memory_bytes, _, _)| ProcessMetric {
                    pid: *pid,
                    name: name.clone(),
                    memory_bytes: *memory_bytes,
                    cpu_percent: None,
                })
                .collect(),
        );
        return (None, processes);
    };

    if curr.cpu_total < prev.cpu_total {
        // 32-bit counter wrap (e.g. macOS host_cpu_load_info): re-anchor without stale percentages.
        let processes = top_processes(
            curr.processes
                .iter()
                .map(|(pid, name, memory_bytes, _, _)| ProcessMetric {
                    pid: *pid,
                    name: name.clone(),
                    memory_bytes: *memory_bytes,
                    cpu_percent: None,
                })
                .collect(),
        );
        return (None, processes);
    }

    if curr.cpu_total == prev.cpu_total {
        let processes = top_processes(
            curr.processes
                .iter()
                .map(|(pid, name, memory_bytes, _, start_tag)| {
                    let cached = prev
                        .process_percents
                        .get(pid)
                        .filter(|(prev_start, _)| prev_start == start_tag)
                        .map(|(_, pct)| *pct);
                    ProcessMetric {
                        pid: *pid,
                        name: name.clone(),
                        memory_bytes: *memory_bytes,
                        cpu_percent: cached,
                    }
                })
                .collect(),
        );
        return (prev.percent, processes);
    }

    let total_delta = curr.cpu_total.saturating_sub(prev.cpu_total);
    let busy_delta = curr.cpu_busy.saturating_sub(prev.cpu_busy).min(total_delta);
    let cpu_percent = percent(u128::from(busy_delta), u128::from(total_delta));

    let proc_denom = match curr.basis {
        ProcCpuBasis::SystemTicks => u128::from(total_delta),
        ProcCpuBasis::WallNs(cpus) => curr
            .sampled_at
            .saturating_duration_since(prev.sampled_at)
            .as_nanos()
            .saturating_mul(u128::from(cpus.max(1))),
    };

    let processes = top_processes(
        curr.processes
            .iter()
            .map(|(pid, name, memory_bytes, cpu, start_tag)| {
                let proc_cpu = match (cpu, prev.processes.get(pid)) {
                    (Some(curr_val), Some((prev_start, prev_val)))
                        if prev_start == start_tag && curr_val >= prev_val && proc_denom > 0 =>
                    {
                        percent(u128::from(curr_val - prev_val), proc_denom)
                    }
                    _ => None,
                };
                ProcessMetric {
                    pid: *pid,
                    name: name.clone(),
                    memory_bytes: *memory_bytes,
                    cpu_percent: proc_cpu,
                }
            })
            .collect(),
    );

    (cpu_percent, processes)
}

fn percent(used: u128, total: u128) -> Option<f64> {
    if total == 0 {
        return None;
    }
    let raw = (used as f64 / total as f64) * 100.0;
    if !raw.is_finite() {
        return None;
    }
    let rounded = (raw * 100.0).round() / 100.0;
    Some(rounded.clamp(0.0, 100.0))
}

fn top_processes(mut processes: Vec<ProcessMetric>) -> Vec<ProcessMetric> {
    processes.sort_by(|a, b| {
        b.memory_bytes
            .cmp(&a.memory_bytes)
            .then_with(|| {
                b.cpu_percent
                    .unwrap_or(-1.0)
                    .total_cmp(&a.cpu_percent.unwrap_or(-1.0))
            })
            .then_with(|| a.pid.cmp(&b.pid))
    });
    processes.truncate(MAX_PROCESSES);
    processes
}

#[cfg(unix)]
fn root_disk_usage() -> io::Result<(u64, u64)> {
    // SAFETY: `statvfs` is plain data, for which zeros are valid.
    let mut status: libc::statvfs = unsafe { std::mem::zeroed() };
    // SAFETY: `"/"` is NUL-terminated and `status` is writable.
    if unsafe { libc::statvfs(c"/".as_ptr(), &mut status) } != 0 {
        return Err(io::Error::last_os_error());
    }
    let block = if status.f_frsize > 0 {
        status.f_frsize as u64
    } else {
        status.f_bsize as u64
    };
    let total = (status.f_blocks as u64).saturating_mul(block);
    let free = (status.f_bavail as u64).saturating_mul(block);
    Ok((total, free.min(total)))
}

#[cfg(target_os = "macos")]
#[repr(C)]
struct MachTimebaseInfo {
    numer: u32,
    denom: u32,
}

#[cfg(target_os = "macos")]
unsafe extern "C" {
    fn mach_host_self() -> libc::mach_port_t;
    fn mach_timebase_info(info: *mut MachTimebaseInfo) -> libc::c_int;
}

#[cfg(target_os = "macos")]
fn mach_host() -> libc::mach_port_t {
    static HOST: OnceLock<libc::mach_port_t> = OnceLock::new();
    // SAFETY: acquires the host send right once for the process lifetime.
    *HOST.get_or_init(|| unsafe { mach_host_self() })
}

#[cfg(target_os = "macos")]
fn mach_ticks_to_ns(ticks: u64) -> u64 {
    static TIMEBASE: OnceLock<(u64, u64)> = OnceLock::new();
    let &(numer, denom) = TIMEBASE.get_or_init(|| {
        let mut info = MachTimebaseInfo { numer: 1, denom: 1 };
        // SAFETY: `info` is a valid `MachTimebaseInfo` struct.
        if unsafe { mach_timebase_info(&raw mut info) } == libc::KERN_SUCCESS && info.denom > 0 {
            (u64::from(info.numer), u64::from(info.denom))
        } else {
            (1, 1)
        }
    });
    u64::try_from(u128::from(ticks).saturating_mul(u128::from(numer)) / u128::from(denom))
        .unwrap_or(u64::MAX)
}

#[cfg(target_os = "macos")]
fn sysctl_u64(name: &std::ffi::CStr) -> io::Result<u64> {
    let mut bytes = [0u8; 8];
    let mut length = bytes.len();
    // SAFETY: `bytes` holds `length` bytes and `name` is NUL-terminated.
    if unsafe {
        libc::sysctlbyname(
            name.as_ptr(),
            bytes.as_mut_ptr().cast(),
            &mut length,
            ptr::null_mut(),
            0,
        )
    } != 0
    {
        return Err(io::Error::last_os_error());
    }
    match length {
        8 => Ok(u64::from_ne_bytes(bytes)),
        4 => Ok(u64::from(u32::from_ne_bytes([
            bytes[0], bytes[1], bytes[2], bytes[3],
        ]))),
        _ => Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("unexpected sysctl size {length}"),
        )),
    }
}

#[cfg(target_os = "macos")]
fn macos_memory() -> io::Result<(u64, u64)> {
    let total = sysctl_u64(c"hw.memsize")?;
    let page_size = sysctl_u64(c"hw.pagesize")
        .ok()
        .filter(|&size| size > 0)
        .unwrap_or_else(|| {
            // SAFETY: `sysconf(_SC_PAGESIZE)` takes no pointers.
            let pagesize = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
            u64::try_from(pagesize).unwrap_or(16384).max(1)
        });
    // SAFETY: `vm_statistics64` is plain data.
    let mut stats: libc::vm_statistics64 = unsafe { std::mem::zeroed() };
    let mut count = libc::HOST_VM_INFO64_COUNT;
    // SAFETY: `stats` holds `HOST_VM_INFO64_COUNT` natural_t-sized slots.
    let status = unsafe {
        libc::host_statistics64(
            mach_host(),
            libc::HOST_VM_INFO64,
            (&raw mut stats).cast(),
            &mut count,
        )
    };
    if status != libc::KERN_SUCCESS {
        return Err(io::Error::other(format!(
            "host_statistics64 failed with status {status}"
        )));
    }
    let free = u64::from(stats.free_count);
    let inactive = u64::from(stats.inactive_count);
    let speculative = u64::from(stats.speculative_count);
    // Estimate non-overlapping reclaimable memory: non-speculative free + inactive pages
    // (XNU already accounts for volatile purgeable pages inside `inactive_count`).
    let available = free
        .saturating_sub(speculative)
        .saturating_add(inactive)
        .saturating_mul(page_size)
        .min(total);
    Ok((total, available))
}

#[cfg(target_os = "macos")]
fn macos_cpu() -> io::Result<(u64, u64)> {
    // SAFETY: `host_cpu_load_info` is plain data.
    let mut cpu: libc::host_cpu_load_info = unsafe { std::mem::zeroed() };
    let mut count = libc::HOST_CPU_LOAD_INFO_COUNT;
    // SAFETY: `cpu` holds `HOST_CPU_LOAD_INFO_COUNT` integers.
    let status = unsafe {
        libc::host_statistics(
            mach_host(),
            libc::HOST_CPU_LOAD_INFO,
            (&raw mut cpu).cast(),
            &mut count,
        )
    };
    if status != libc::KERN_SUCCESS {
        return Err(io::Error::other(format!(
            "host_statistics failed with status {status}"
        )));
    }
    let user = u64::from(cpu.cpu_ticks[libc::CPU_STATE_USER as usize]);
    let system = u64::from(cpu.cpu_ticks[libc::CPU_STATE_SYSTEM as usize]);
    let idle = u64::from(cpu.cpu_ticks[libc::CPU_STATE_IDLE as usize]);
    let nice = u64::from(cpu.cpu_ticks[libc::CPU_STATE_NICE as usize]);
    let busy = user.saturating_add(system).saturating_add(nice);
    let total = busy.saturating_add(idle);
    Ok((busy, total))
}

#[cfg(target_os = "macos")]
fn macos_proc_name(pid: libc::pid_t) -> String {
    let mut buf = [0u8; 256];
    // SAFETY: `buf` holds `buf.len()` bytes.
    let len = unsafe { libc::proc_name(pid, buf.as_mut_ptr().cast(), buf.len() as u32) };
    if len > 0 {
        let slice = &buf[..(len as usize).min(buf.len())];
        let end = slice.iter().position(|&b| b == 0).unwrap_or(slice.len());
        let name = String::from_utf8_lossy(&slice[..end]).into_owned();
        if !name.is_empty() {
            return name;
        }
    }
    let mut path_buf = vec![0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
    // SAFETY: `path_buf` holds its length in bytes.
    let path_len =
        unsafe { libc::proc_pidpath(pid, path_buf.as_mut_ptr().cast(), path_buf.len() as u32) };
    if path_len > 0 {
        let slice = &path_buf[..(path_len as usize).min(path_buf.len())];
        let path_str = String::from_utf8_lossy(slice);
        if let Some(file_name) = std::path::Path::new(path_str.as_ref()).file_name() {
            return file_name.to_string_lossy().into_owned();
        }
    }
    String::new()
}

#[cfg(target_os = "macos")]
fn macos_processes() -> Vec<RawProcess> {
    // SAFETY: null buffer queries the current process count.
    let count = unsafe { libc::proc_listallpids(ptr::null_mut(), 0) };
    if count <= 0 {
        return Vec::new();
    }
    let mut pids = vec![0 as libc::pid_t; count as usize + 64];
    let size = std::mem::size_of_val(pids.as_slice()) as libc::c_int;
    // SAFETY: `pids` holds `size` bytes.
    let actual = unsafe { libc::proc_listallpids(pids.as_mut_ptr().cast(), size) };
    if actual <= 0 {
        return Vec::new();
    }
    pids.truncate(actual as usize);
    let mut seen = HashSet::with_capacity(pids.len());
    let mut out = Vec::new();
    let expected_size = size_of::<libc::proc_taskallinfo>() as libc::c_int;

    for pid in pids {
        if pid <= 0 || !seen.insert(pid) {
            continue;
        }
        // SAFETY: `proc_taskallinfo` is plain data.
        let mut info: libc::proc_taskallinfo = unsafe { std::mem::zeroed() };
        // SAFETY: `info` holds `expected_size` bytes.
        let read = unsafe {
            libc::proc_pidinfo(
                pid,
                libc::PROC_PIDTASKALLINFO,
                0,
                (&raw mut info).cast(),
                expected_size,
            )
        };
        if read != expected_size {
            continue;
        }
        let name = macos_proc_name(pid);
        if name.is_empty() {
            continue;
        }
        let cpu_ns = mach_ticks_to_ns(
            info.ptinfo
                .pti_total_user
                .saturating_add(info.ptinfo.pti_total_system),
        );
        let start_tag = info
            .pbsd
            .pbi_start_tvsec
            .wrapping_mul(1_000_000)
            .wrapping_add(info.pbsd.pbi_start_tvusec);
        out.push((
            pid as u32,
            name,
            info.ptinfo.pti_resident_size,
            Some(cpu_ns),
            start_tag,
        ));
    }
    out
}

#[cfg(target_os = "macos")]
fn sample() -> io::Result<RawSample> {
    let (memory_total_bytes, memory_available_bytes) = macos_memory()?;
    let (disk_total_bytes, disk_free_bytes) = root_disk_usage()?;
    let (cpu_busy, cpu_total) = macos_cpu()?;
    let num_cpus = std::thread::available_parallelism().map_or(1, |n| n.get() as u64);
    let processes = macos_processes();
    Ok(RawSample {
        cpu_busy,
        cpu_total,
        basis: ProcCpuBasis::WallNs(num_cpus),
        memory_total_bytes,
        memory_available_bytes,
        disk_total_bytes,
        disk_free_bytes,
        processes,
        sampled_at: Instant::now(),
    })
}

#[cfg(any(target_os = "linux", test))]
pub fn parse_meminfo(text: &str) -> Option<(u64, u64)> {
    let mut total_kb = None;
    let mut available_kb = None;
    let mut free_kb = 0u64;
    let mut buffers_kb = 0u64;
    let mut cached_kb = 0u64;
    for line in text.lines() {
        let Some((key, rest)) = line.split_once(':') else {
            continue;
        };
        let Some(value) = rest
            .split_whitespace()
            .next()
            .and_then(|token| token.parse::<u64>().ok())
        else {
            continue;
        };
        match key {
            "MemTotal" => total_kb = Some(value),
            "MemAvailable" => available_kb = Some(value),
            "MemFree" => free_kb = value,
            "Buffers" => buffers_kb = value,
            "Cached" => cached_kb = value,
            _ => {}
        }
    }
    let total = total_kb?.saturating_mul(1024);
    let available = available_kb
        .unwrap_or_else(|| free_kb.saturating_add(buffers_kb).saturating_add(cached_kb))
        .saturating_mul(1024)
        .min(total);
    Some((total, available))
}

#[cfg(any(target_os = "linux", test))]
pub fn parse_proc_stat_cpu(text: &str) -> Option<(u64, u64)> {
    let line = text.lines().find(|line| line.starts_with("cpu "))?;
    // First 8 CPU columns: user, nice, system, idle, iowait, irq, softirq, steal.
    // Guest columns (9-10) are already included in user/nice.
    let fields: Vec<u64> = line
        .split_whitespace()
        .skip(1)
        .take(8)
        .map(|token| token.parse::<u64>().ok())
        .collect::<Option<Vec<u64>>>()?;
    if fields.len() < 4 {
        return None;
    }
    let idle = fields[3].saturating_add(fields.get(4).copied().unwrap_or(0));
    let total = fields.iter().copied().fold(0u64, u64::saturating_add);
    let busy = total.saturating_sub(idle);
    Some((busy, total))
}

#[cfg(any(target_os = "linux", test))]
pub fn parse_proc_pid_stat(text: &str) -> Option<(&str, u64, u64, u64)> {
    let open = text.find('(')?;
    let close = text.rfind(')')?;
    if close <= open {
        return None;
    }
    let comm = &text[open + 1..close];
    let rest = text.get(close + 1..)?.trim_start();
    let fields: Vec<&str> = rest.split_whitespace().collect();
    // Fields after `(comm)` start at index 0 = state (field 3):
    // utime = field 14 -> index 11, stime = field 15 -> index 12,
    // starttime = field 22 -> index 19, rss = field 24 -> index 21.
    let utime: u64 = fields.get(11)?.parse().ok()?;
    let stime: u64 = fields.get(12)?.parse().ok()?;
    let starttime: u64 = fields.get(19)?.parse().ok()?;
    let rss_pages: u64 = fields.get(21)?.parse().ok()?;
    Some((comm, utime.saturating_add(stime), rss_pages, starttime))
}

#[cfg(target_os = "linux")]
fn linux_processes() -> Vec<RawProcess> {
    // SAFETY: `sysconf(_SC_PAGESIZE)` takes no pointers.
    let page_size = unsafe { libc::sysconf(libc::_SC_PAGESIZE) };
    let page_size = u64::try_from(page_size).unwrap_or(4096).max(1);
    let Ok(entries) = std::fs::read_dir("/proc") else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for entry in entries.flatten() {
        let Some(pid) = entry
            .file_name()
            .to_str()
            .and_then(|name| name.parse::<u32>().ok())
            .filter(|&pid| pid > 0)
        else {
            continue;
        };
        let proc_dir = entry.path();
        let Ok(stat) = std::fs::read_to_string(proc_dir.join("stat")) else {
            continue;
        };
        let Some((stat_comm, ticks, rss_pages, starttime)) = parse_proc_pid_stat(&stat) else {
            continue;
        };
        let comm = std::fs::read_to_string(proc_dir.join("comm"))
            .ok()
            .map(|text| text.trim_end_matches(['\r', '\n']).to_string())
            .filter(|name| !name.is_empty())
            .unwrap_or_else(|| stat_comm.to_string());
        if comm.is_empty() {
            continue;
        }
        out.push((
            pid,
            comm,
            rss_pages.saturating_mul(page_size),
            Some(ticks),
            starttime,
        ));
    }
    out
}

#[cfg(target_os = "linux")]
fn sample() -> io::Result<RawSample> {
    let meminfo = std::fs::read_to_string("/proc/meminfo")?;
    let (memory_total_bytes, memory_available_bytes) = parse_meminfo(&meminfo)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "cannot parse /proc/meminfo"))?;
    let stat = std::fs::read_to_string("/proc/stat")?;
    let (cpu_busy, cpu_total) = parse_proc_stat_cpu(&stat)
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidData, "cannot parse /proc/stat"))?;
    let (disk_total_bytes, disk_free_bytes) = root_disk_usage()?;
    let processes = linux_processes();
    Ok(RawSample {
        cpu_busy,
        cpu_total,
        basis: ProcCpuBasis::SystemTicks,
        memory_total_bytes,
        memory_available_bytes,
        disk_total_bytes,
        disk_free_bytes,
        processes,
        sampled_at: Instant::now(),
    })
}

#[cfg(windows)]
fn filetime_u64(time: windows_sys::Win32::Foundation::FILETIME) -> u64 {
    (u64::from(time.dwHighDateTime) << 32) | u64::from(time.dwLowDateTime)
}

#[cfg(windows)]
#[repr(C)]
#[derive(Default)]
#[allow(dead_code)]
struct ProcessMemoryCounters {
    cb: u32,
    page_fault_count: u32,
    peak_working_set_size: usize,
    working_set_size: usize,
    quota_peak_paged_pool_usage: usize,
    quota_paged_pool_usage: usize,
    quota_peak_non_paged_pool_usage: usize,
    quota_non_paged_pool_usage: usize,
    pagefile_usage: usize,
    peak_pagefile_usage: usize,
}

#[cfg(windows)]
type GetProcessMemoryInfoFn = unsafe extern "system" fn(
    windows_sys::Win32::Foundation::HANDLE,
    *mut ProcessMemoryCounters,
    u32,
) -> i32;

#[cfg(windows)]
fn process_memory_fn() -> Option<GetProcessMemoryInfoFn> {
    use windows_sys::Win32::System::LibraryLoader::{GetModuleHandleW, GetProcAddress};
    static FN: OnceLock<Option<GetProcessMemoryInfoFn>> = OnceLock::new();
    *FN.get_or_init(|| {
        let kernel32 = crate::service::wide("kernel32.dll");
        // SAFETY: `kernel32` is NUL-terminated and stays loaded for the process lifetime.
        let module = unsafe { GetModuleHandleW(kernel32.as_ptr()) };
        if module.is_null() {
            return None;
        }
        // SAFETY: symbol name is NUL-terminated.
        let proc = unsafe { GetProcAddress(module, c"K32GetProcessMemoryInfo".as_ptr().cast()) }?;
        // SAFETY: `K32GetProcessMemoryInfo` matches `GetProcessMemoryInfoFn`.
        Some(unsafe {
            std::mem::transmute::<unsafe extern "system" fn() -> isize, GetProcessMemoryInfoFn>(
                proc,
            )
        })
    })
}

#[cfg(windows)]
fn wide_text(text: &[u16]) -> String {
    let length = text
        .iter()
        .position(|&unit| unit == 0)
        .unwrap_or(text.len());
    String::from_utf16_lossy(&text[..length])
}

#[cfg(windows)]
fn windows_processes() -> Vec<RawProcess> {
    use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
    use windows_sys::Win32::Foundation::{CloseHandle, FILETIME, INVALID_HANDLE_VALUE};
    use windows_sys::Win32::System::Diagnostics::ToolHelp::{
        CreateToolhelp32Snapshot, PROCESSENTRY32W, Process32FirstW, Process32NextW,
        TH32CS_SNAPPROCESS,
    };
    use windows_sys::Win32::System::Threading::{
        GetProcessTimes, OpenProcess, PROCESS_QUERY_LIMITED_INFORMATION,
    };

    // SAFETY: no pointer arguments; snapshot closed below.
    let snapshot = unsafe { CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0) };
    if snapshot == INVALID_HANDLE_VALUE {
        return Vec::new();
    }
    let memory_fn = process_memory_fn();
    let mut entry = PROCESSENTRY32W {
        dwSize: size_of::<PROCESSENTRY32W>() as u32,
        ..Default::default()
    };
    let mut out = Vec::new();
    // SAFETY: `snapshot` is open and `entry.dwSize` is initialized.
    let mut more = unsafe { Process32FirstW(snapshot, &mut entry) } != 0;
    while more {
        let pid = entry.th32ProcessID;
        if pid > 0 {
            let name = wide_text(&entry.szExeFile);
            if !name.is_empty() {
                let mut memory_bytes = 0u64;
                let mut cpu_100ns = None;
                let mut start_tag = 0u64;
                // SAFETY: `pid` is a process id; handle is wrapped in `OwnedHandle`.
                let handle = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
                if !handle.is_null() {
                    // SAFETY: `OpenProcess` returned a valid non-null handle.
                    let owned = unsafe { OwnedHandle::from_raw_handle(handle) };
                    if let Some(get_memory) = memory_fn {
                        let mut counters = ProcessMemoryCounters {
                            cb: size_of::<ProcessMemoryCounters>() as u32,
                            ..Default::default()
                        };
                        // SAFETY: `owned` is an open handle and `counters.cb` is initialized.
                        if unsafe {
                            get_memory(
                                owned.as_raw_handle(),
                                &mut counters,
                                size_of::<ProcessMemoryCounters>() as u32,
                            )
                        } != 0
                        {
                            memory_bytes = counters.working_set_size as u64;
                        }
                    }
                    let (mut creation, mut exit, mut kernel, mut user) = (
                        FILETIME::default(),
                        FILETIME::default(),
                        FILETIME::default(),
                        FILETIME::default(),
                    );
                    // SAFETY: `owned` is open and all four `FILETIME` outputs are writable.
                    if unsafe {
                        GetProcessTimes(
                            owned.as_raw_handle(),
                            &mut creation,
                            &mut exit,
                            &mut kernel,
                            &mut user,
                        )
                    } != 0
                    {
                        start_tag = filetime_u64(creation);
                        cpu_100ns = Some(filetime_u64(kernel).saturating_add(filetime_u64(user)));
                    }
                }
                out.push((pid, name, memory_bytes, cpu_100ns, start_tag));
            }
        }
        // SAFETY: `snapshot` is open and `entry.dwSize` stays set.
        more = unsafe { Process32NextW(snapshot, &mut entry) } != 0;
    }
    // SAFETY: `snapshot` is owned here.
    unsafe { CloseHandle(snapshot) };
    out
}

#[cfg(windows)]
fn sample() -> io::Result<RawSample> {
    use windows_sys::Win32::Foundation::FILETIME;
    use windows_sys::Win32::Storage::FileSystem::GetDiskFreeSpaceExW;
    use windows_sys::Win32::System::SystemInformation::{GlobalMemoryStatusEx, MEMORYSTATUSEX};
    use windows_sys::Win32::System::Threading::GetSystemTimes;

    let mut memory = MEMORYSTATUSEX {
        dwLength: size_of::<MEMORYSTATUSEX>() as u32,
        ..Default::default()
    };
    // SAFETY: `memory.dwLength` is set to the struct's size.
    if unsafe { GlobalMemoryStatusEx(&mut memory) } == 0 {
        return Err(io::Error::last_os_error());
    }
    let memory_total_bytes = memory.ullTotalPhys;
    let memory_available_bytes = memory.ullAvailPhys.min(memory_total_bytes);

    let (mut disk_free_bytes, mut disk_total_bytes) = (0u64, 0u64);
    let root = crate::service::wide("C:\\");
    // SAFETY: `root` is NUL-terminated and output pointers are writable.
    if unsafe {
        GetDiskFreeSpaceExW(
            root.as_ptr(),
            &mut disk_free_bytes,
            &mut disk_total_bytes,
            ptr::null_mut(),
        )
    } == 0
    {
        return Err(io::Error::last_os_error());
    }
    let disk_free_bytes = disk_free_bytes.min(disk_total_bytes);

    let (mut idle, mut kernel, mut user) = (
        FILETIME::default(),
        FILETIME::default(),
        FILETIME::default(),
    );
    // SAFETY: all three `FILETIME` pointers are writable.
    if unsafe { GetSystemTimes(&mut idle, &mut kernel, &mut user) } == 0 {
        return Err(io::Error::last_os_error());
    }
    let idle = filetime_u64(idle);
    let kernel = filetime_u64(kernel);
    let user = filetime_u64(user);
    // On Windows, `kernel` includes `idle`.
    let cpu_total = kernel.saturating_add(user);
    let cpu_busy = kernel.saturating_sub(idle).saturating_add(user);

    let processes = windows_processes();
    Ok(RawSample {
        cpu_busy,
        cpu_total,
        basis: ProcCpuBasis::SystemTicks,
        memory_total_bytes,
        memory_available_bytes,
        disk_total_bytes,
        disk_free_bytes,
        processes,
        sampled_at: Instant::now(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_live_system_metrics() {
        let first = read().unwrap();
        assert!(first.memory_total_bytes > 0);
        assert!(first.memory_available_bytes > 0);
        assert!(first.memory_available_bytes <= first.memory_total_bytes);
        assert!(first.disk_total_bytes > 0);
        assert!(first.disk_free_bytes > 0);
        assert!(first.disk_free_bytes <= first.disk_total_bytes);
        assert!(
            first
                .cpu_percent
                .is_some_and(|pct| (0.0..=100.0).contains(&pct)),
            "cpu_percent={:?}",
            first.cpu_percent
        );
        assert!(!first.processes.is_empty());
        assert!(first.processes.len() <= MAX_PROCESSES);
        for window in first.processes.windows(2) {
            assert!(window[0].memory_bytes >= window[1].memory_bytes);
        }
        for process in &first.processes {
            assert!(process.pid > 0);
            assert!(!process.name.is_empty());
        }

        let second = read().unwrap();
        assert!(second.memory_total_bytes > 0);
        assert!(
            second
                .cpu_percent
                .is_some_and(|pct| (0.0..=100.0).contains(&pct))
        );
    }

    #[test]
    fn serializes_metrics_in_camel_case() {
        let value = serde_json::to_value(Metrics {
            cpu_percent: Some(12.5),
            memory_total_bytes: 8_000_000_000,
            memory_available_bytes: 4_000_000_000,
            disk_total_bytes: 64_000_000_000,
            disk_free_bytes: 32_000_000_000,
            processes: vec![ProcessMetric {
                pid: 42,
                name: "worker".into(),
                memory_bytes: 1_048_576,
                cpu_percent: Some(3.25),
            }],
        })
        .unwrap();

        assert_eq!(value["cpuPercent"], 12.5);
        assert_eq!(value["memoryTotalBytes"], 8_000_000_000u64);
        assert_eq!(value["memoryAvailableBytes"], 4_000_000_000u64);
        assert_eq!(value["diskTotalBytes"], 64_000_000_000u64);
        assert_eq!(value["diskFreeBytes"], 32_000_000_000u64);
        assert_eq!(value["processes"][0]["pid"], 42);
        assert_eq!(value["processes"][0]["name"], "worker");
        assert_eq!(value["processes"][0]["memoryBytes"], 1_048_576u64);
        assert_eq!(value["processes"][0]["cpuPercent"], 3.25);
    }

    #[test]
    fn sorts_and_truncates_top_ten_processes() {
        let input: Vec<ProcessMetric> = (1..=15u32)
            .map(|i| ProcessMetric {
                pid: i,
                name: format!("p{i}"),
                memory_bytes: if i <= 3 { 500 } else { u64::from(i) * 10 },
                cpu_percent: if i <= 3 { Some(f64::from(i)) } else { None },
            })
            .collect();
        let top = top_processes(input);
        assert_eq!(top.len(), 10);
        // Highest memory first (500), broken by cpu_percent descending (3.0, 2.0, 1.0)
        assert_eq!(top[0].pid, 3);
        assert_eq!(top[1].pid, 2);
        assert_eq!(top[2].pid, 1);
        assert_eq!(top[3].pid, 15);
        assert_eq!(top[9].pid, 9);
    }

    #[test]
    fn parses_linux_proc_meminfo() {
        let meminfo = "\
MemTotal:        8192000 kB
MemFree:         1024000 kB
MemAvailable:    4096000 kB
Buffers:          256000 kB
Cached:          1024000 kB
";
        assert_eq!(
            parse_meminfo(meminfo),
            Some((8_192_000 * 1024, 4_096_000 * 1024))
        );

        let legacy = "\
MemTotal:        2048000 kB
MemFree:          512000 kB
Buffers:          128000 kB
Cached:           384000 kB
";
        assert_eq!(
            parse_meminfo(legacy),
            Some((2_048_000 * 1024, 1_024_000 * 1024))
        );

        assert_eq!(parse_meminfo("MemFree: 100 kB\n"), None);
    }

    #[test]
    fn parses_linux_proc_stat_cpu() {
        let stat = "\
cpu  1000 50 300 8000 200 10 40 0 99 88
cpu0 500 25 150 4000 100 5 20 0 50 44
";
        // busy = 1000 + 50 + 300 + 10 + 40 + 0 = 1400; total = 1400 + 8000 + 200 = 9600
        assert_eq!(parse_proc_stat_cpu(stat), Some((1400, 9600)));
        assert_eq!(parse_proc_stat_cpu("intr 1 2 3\n"), None);
        assert_eq!(parse_proc_stat_cpu("cpu 1 2\n"), None);
        assert_eq!(parse_proc_stat_cpu("cpu 10 bad 30 40\n"), None);
    }

    #[test]
    fn percent_handles_boundaries_and_rounding() {
        assert_eq!(percent(0, 0), None);
        assert_eq!(percent(50, 0), None);
        assert_eq!(percent(0, 100), Some(0.0));
        assert_eq!(percent(1, 3), Some(33.33));
        assert_eq!(percent(2, 3), Some(66.67));
        assert_eq!(percent(250, 100), Some(100.0));
    }

    #[test]
    fn build_from_samples_handles_first_regression_reuse_and_wall_ns() {
        let t0 = Instant::now();
        let t1 = t0 + Duration::from_secs(1);

        let base = RawSample {
            cpu_busy: 100,
            cpu_total: 200,
            basis: ProcCpuBasis::SystemTicks,
            memory_total_bytes: 1024,
            memory_available_bytes: 512,
            disk_total_bytes: 2048,
            disk_free_bytes: 1024,
            processes: vec![
                (10, "alpha".into(), 500, Some(50), 1001),
                (20, "reused".into(), 400, Some(80), 2001),
                (30, "reused-higher".into(), 300, Some(10), 3001),
            ],
            sampled_at: t0,
        };

        // 1. First call (`prev == None`) produces None percentages.
        let (first_cpu, first_procs) = build_from_samples(None, &base);
        assert_eq!(first_cpu, None);
        assert!(first_procs.iter().all(|p| p.cpu_percent.is_none()));

        let prev_state = SampleState {
            cpu_busy: 100,
            cpu_total: 200,
            sampled_at: t0,
            percent: Some(42.5),
            processes: HashMap::from([(10, (1001, 50)), (20, (2001, 80)), (30, (3001, 10))]),
            process_percents: HashMap::from([(10, (1001, 12.0)), (30, (3001, 5.0))]),
        };

        // 2. Unchanged (`curr.cpu_total == prev.cpu_total`) returns cached percentages only for matching start_tag.
        let (same_cpu, same_procs) = build_from_samples(Some(&prev_state), &base);
        assert_eq!(same_cpu, Some(42.5));
        assert_eq!(
            same_procs.iter().find(|p| p.pid == 10).unwrap().cpu_percent,
            Some(12.0)
        );

        // 2b. Counter wrap (`curr.cpu_total < prev.cpu_total`) returns None so baseline can re-anchor.
        let wrapped = RawSample {
            cpu_busy: 10,
            cpu_total: 20,
            ..base
        };
        let (wrap_cpu, wrap_procs) = build_from_samples(Some(&prev_state), &wrapped);
        assert_eq!(wrap_cpu, None);
        assert!(wrap_procs.iter().all(|p| p.cpu_percent.is_none()));

        // 3. Normal SystemTicks delta + PID reuse guard (both lower ticks and higher ticks with new start_tag -> None).
        let curr_ticks = RawSample {
            cpu_busy: 150,
            cpu_total: 300,
            basis: ProcCpuBasis::SystemTicks,
            memory_total_bytes: 1024,
            memory_available_bytes: 512,
            disk_total_bytes: 2048,
            disk_free_bytes: 1024,
            processes: vec![
                (10, "alpha".into(), 500, Some(75), 1001), // +25 / 100 = 25.0%
                (20, "reused".into(), 400, Some(10), 2001), // 10 < 80 -> None
                (30, "reused-higher".into(), 300, Some(30), 3002), // different start_tag -> None
            ],
            sampled_at: t1,
        };
        let (sys_cpu, sys_procs) = build_from_samples(Some(&prev_state), &curr_ticks);
        assert_eq!(sys_cpu, Some(50.0));
        assert_eq!(
            sys_procs.iter().find(|p| p.pid == 10).unwrap().cpu_percent,
            Some(25.0)
        );
        assert_eq!(
            sys_procs.iter().find(|p| p.pid == 20).unwrap().cpu_percent,
            None
        );
        assert_eq!(
            sys_procs.iter().find(|p| p.pid == 30).unwrap().cpu_percent,
            None
        );

        // 4. WallNs denominator on multi-core (1s * 2 CPUs = 2e9 ns; 5e8 ns -> 25.0%).
        let curr_wall = RawSample {
            cpu_busy: 150,
            cpu_total: 300,
            basis: ProcCpuBasis::WallNs(2),
            memory_total_bytes: 1024,
            memory_available_bytes: 512,
            disk_total_bytes: 2048,
            disk_free_bytes: 1024,
            processes: vec![(10, "alpha".into(), 500, Some(50 + 500_000_000), 1001)],
            sampled_at: t1,
        };
        let (_, wall_procs) = build_from_samples(Some(&prev_state), &curr_wall);
        assert_eq!(
            wall_procs.iter().find(|p| p.pid == 10).unwrap().cpu_percent,
            Some(25.0)
        );

        // 5. Zero wall-time delta (`proc_denom == 0`) yields None for process CPU.
        let curr_zero_wall = RawSample {
            sampled_at: t0,
            ..curr_wall
        };
        let (_, zero_procs) = build_from_samples(Some(&prev_state), &curr_zero_wall);
        assert_eq!(
            zero_procs.iter().find(|p| p.pid == 10).unwrap().cpu_percent,
            None
        );
    }

    #[test]
    fn parses_linux_proc_pid_stat() {
        let line = "4242 (Web (Content) #1) S 1 4242 4242 0 -1 4194304 10 0 0 0 150 50 0 0 20 0 4 0 12345 999999 512 18446744073709551615 0 0 0 0 0 0 0 0 0 0 0 0 17 0 0 0 0 0 0";
        assert_eq!(
            parse_proc_pid_stat(line),
            Some(("Web (Content) #1", 200, 512, 12345))
        );
        assert_eq!(parse_proc_pid_stat("invalid"), None);
    }
}
