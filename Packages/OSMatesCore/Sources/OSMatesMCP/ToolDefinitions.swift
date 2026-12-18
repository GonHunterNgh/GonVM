import OSMatesDomain

// Schemas keep to what every client takes (ADR-0036, `ToolSchemaRules`): an object at the root, one string type per
// node, string enums only, no combinators. Bounds are documentation; the tools check them.
extension VirtualMachineToolbox {
    public static let allTools: [MCPTool] =
        machineTools + snapshotTools + guestTools + screenTools + elementTools + jobTools

    private static func object(
        _ properties: [String: JSONValue], required: [String] = [], description: String? = nil
    ) -> JSONValue {
        var schema: [String: JSONValue] = [
            "type": "object", "properties": .object(properties), "additionalProperties": false,
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map(JSONValue.string))
        }
        schema["description"] = description.map(JSONValue.string)
        return .object(schema)
    }

    private static func annotations(readOnly: Bool, destructive: Bool = false, openWorld: Bool = false) -> JSONValue {
        var hints: [String: JSONValue] = ["readOnlyHint": .bool(readOnly), "openWorldHint": .bool(openWorld)]
        if readOnly {
            hints["idempotentHint"] = true
        } else {
            hints["destructiveHint"] = .bool(destructive)
        }
        return .object(hints)
    }

    private static func string(_ description: String, _ values: [String]? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "string", "description": .string(description)]
        schema["enum"] = values.map { .array($0.map(JSONValue.string)) }
        return .object(schema)
    }

    private static func integer(_ description: String, _ range: ClosedRange<Int>) -> JSONValue {
        [
            "type": "integer", "description": .string(description),
            "minimum": .number(Double(range.lowerBound)), "maximum": .number(Double(range.upperBound)),
        ]
    }

    private static func boolean(_ description: String) -> JSONValue {
        ["type": "boolean", "description": .string(description)]
    }

    private static func strings(_ description: String) -> JSONValue {
        ["type": "array", "items": ["type": "string"], "description": .string(description)]
    }

    private static let vm = string("Name, host name or ID.")
    private static let usbDevice = string("vendor:product in hex.")
    private static let usbSerial = string("If two share the ID.")
    private static let queue = boolean("Wait when 2 macOS VMs run (Apple limit); false refuses. Default true.")
    private static let waitSeconds = integer("Seconds to wait before returning a job; default 20.", 0...30)
    private static let coordinateSpace = string(
        "display (default): display pixels; screenshot: scaled to screenshot_width; normalized_1000: 0..999.",
        CoordinateSpace.Kind.names)
    private static let screenshotWidth = integer("Scaled screenshot width for screenshot coordinates.", 1...8192)
    private static let display = integer("Display index from 0 (default).", 0...(DisplaySpec.counts.upperBound - 1))
    private static let inputDisplay = integer(
        "Display index for coordinates, frame_id and screenshot; default 0.",
        0...(DisplaySpec.counts.upperBound - 1))
    private static let maxLongEdge = integer("Max image long edge in pixels; default 1280.", 256...2576)
    private static let format = string("Default jpeg.", ["jpeg", "png"])
    private static let region: JSONValue = [
        "type": "array", "items": ["type": "number"], "minItems": 4, "maxItems": 4,
        "description": "[x0, y0, x1, y1] in coordinate_space.",
    ]
    private static let environment = strings("Extra env vars as NAME=value.")
    private static let copies: JSONValue = [
        "type": "array",
        "items": object(
            [
                "host_path": string("Absolute path on this Mac."),
                "guest_path": string("Absolute path in the guest."),
            ], required: ["host_path", "guest_path"]),
    ]
    private static let copiesOut: JSONValue = copies.merging([
        "description": "Copied back to this Mac afterwards (quarantined)."
    ])

    private static let machineTools: [MCPTool] = [
        MCPTool(
            name: "vm_list", title: "List virtual machines",
            description: """
                Lists the running and suspended virtual machines, with their state and display size, the machines \
                being created, with their progress or why they were interrupted, and the templates: stopped machines \
                that never start, which vm_clone makes new machines from. Pass include_stopped to also list the \
                machines that are stopped.
                """,
            inputSchema: object(["include_stopped": boolean("Default false.")]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "vm_info", title: "Describe a virtual machine",
            description: """
                Describes a machine: state, system, resources, origin, display, frame, guest agent (OS, addresses, \
                macOS accessibility), signed-in user and prompts, host reach and share drives, snapshots, disk space, \
                pending volume growth and fragmentation. Sound gives mute, microphone, macOS permission, Windows \
                stream frames/peak/latency or thisRun; camera gives its state; while running unpaused, activity gives \
                5-second guest CPU and host CPU and power.
                """,
            inputSchema: object(["vm": vm], required: ["vm"]), annotations: annotations(readOnly: true)),
        MCPTool(
            name: "vm_forward", title: "Forward this Mac's ports to a virtual machine",
            description: """
                Forwards ports of this Mac's localhost (127.0.0.1 and ::1) to the guest through its guest agent, to \
                the guest's localhost unless an address the guest has is given, now and at its next starts. add takes \
                "8080:80", "15353:53/udp" or "9000:[::1]:9000"; remove takes "8080" or "15353/udp"; with neither it \
                lists them. Mac ports below 1024 are refused: only root binds them there. The person approves each \
                addition. A program on this Mac that binds the same port later loses its localhost clients to the \
                forward until the forward goes. Clones get none.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "add": strings(
                        "Forwards to add, such as \"8080:80\", \"15353:53/udp\" or \"9000:[::1]:9000\"."),
                    "remove": strings("Forwards to remove, such as \"8080\" or \"15353/udp\"."),
                ], required: ["vm"]),
            // A removal resets the forward's connections, and an addition replaces the forward of its port.
            annotations: annotations(readOnly: false, destructive: true)),
        MCPTool(
            name: "vm_egress", title: "Narrow or ask for a virtual machine's network access",
            description: """
                Narrows what a machine may reach: mode allowlist lets out only its rules, blocked nothing; remove \
                takes rules out. Only the person widens it: request asks them for one rule. Alone it says the mode, \
                rules, path, and what the filter allowed and refused. On NAT or a shared network a running Linux or \
                macOS machine loses its network when blocked, and with allowlist until vm_stop, then vm_start.
                """,
            inputSchema: object(
                [
                    "vm": vm, "mode": string("Narrower than the machine's now.", ["allowlist", "blocked"]),
                    "remove": strings("Rules to take out, such as \"example.com\" or \"tcp host:8080\"."),
                    "request": string("A rule to ask the person for, as \"pypi.org\"."),
                    "reason": string("Why the task needs it, for the person."),
                ], required: ["vm"]),
            annotations: annotations(readOnly: false, destructive: true)),
        MCPTool(
            name: "vm_usb_devices", title: "List USB devices",
            description: """
                Lists the USB devices given to OSMates in macOS's Virtual Machine Accessories menu and those the \
                machine remembers.
                """,
            inputSchema: object(["vm": vm], required: ["vm"]), annotations: annotations(readOnly: true)),
        MCPTool(
            name: "vm_usb_attach", title: "Attach a USB device",
            description: """
                Attaches a USB device to a running machine, which remembers it and saves no memory meanwhile. A \
                limited network refuses network devices.
                """,
            inputSchema: object(["vm": vm, "device": usbDevice, "serial": usbSerial], required: ["vm", "device"]),
            annotations: annotations(readOnly: false)),
        MCPTool(
            name: "vm_usb_detach", title: "Detach a USB device", description: "Detaches a USB device and forgets it.",
            inputSchema: object(["vm": vm, "device": usbDevice, "serial": usbSerial], required: ["vm", "device"]),
            annotations: annotations(readOnly: false, destructive: true)),
        MCPTool(
            name: "vm_create", title: "Create a virtual machine",
            description: """
                Creates a VM from a catalog image (debian-13, ubuntu-26.04-desktop, debian-13-desktop, omarchy, \
                fedora-44-workstation-iso, -iso images), an arm64 Linux disk image URL+checksum or host path, macos \
                (newest or IPSW), or windows (Windows 11 arm64 ISO). Desktop images auto sign in and need a password. \
                The first macos creation downloads its image and sets up account, agent and locale; windows installs \
                in ~20 min. Use start to boot once created, or resume for an interrupted creation.
                """,
            inputSchema: object(
                [
                    "name": string("VM name, e.g. \"Build Server\"."),
                    "image": string("Catalog ID (default debian-13), arm64 Linux https URL, or host path."),
                    "checksum": string("For URL images: sha256:<hex>, sha512:<hex>, or checksum file https URL."),
                    "user_data": [
                        "type": "string", "maxLength": .number(Double(GuestUserData.maximumSize)),
                        "description": .string("Linux cloud-init user-data (not omarchy or -iso images)."),
                    ],
                    "password": string(
                        "Account password. macos/windows: kept in Keychain for vm_sign_in. linux: hashed, required for desktops."),
                    "installation_media": string("windows: Win11 arm64 ISO path. macos: IPSW path. Pass again with resume."),
                    "edition": string("windows: pro (default), home, home-single-language, pro-workstations, pro-education, education, enterprise."),
                    "product_key": string("windows: user's product key (required for home)."),
                    "language": string("Display language (macos: comma-separated; linux: de; windows: ISO tag like de-DE)."),
                    "region": string("Region/locale (e.g. GB, en_GB, en-DE). Default: Mac's."),
                    "keyboard": string("Comma-separated keyboard layouts (default US)."),
                    "time_zone": string("IANA time zone (or Windows zone for windows). Default: Mac's."),
                    "resume": boolean("Resume interrupted creation of this name."),
                    "start": boolean("Start after creating; default false."),
                    "engine": string(
                        "Linux engine: hypervisor (3D/sound/camera) or virtualization (Rosetta).",
                        VirtualMachineEngineKind.allCases.map(\.rawValue)),
                    "remote_login": boolean("macos: enable Remote Login (SSH)."),
                    "cpus": integer("vCPUs; default 4.", 1...32),
                    "memory_gib": integer("RAM GiB; default 4 (8 for macos/windows).", 1...256),
                    "disk_gib": integer(
                        "Disk GiB; default 32 (64 for macos/windows).",
                        Int(
                            MachineConfiguration.minimumDiskSize >> 30)...Int(
                                MachineConfiguration.maximumDiskSize >> 30)),
                    "display": object(
                        [
                            "width": integer("Pixels (windows: multiple of 8, >= 1024*scale).", 320...8192),
                            "height": integer("Pixels (windows: >= 720*scale).", 320...8192),
                            "scale": integer("1 (100%, default) or 2 (200%).", 1...2),
                        ],
                        required: ["width", "height"], description: "Default on windows: 2880x1800 scale 2."),
                    "egress": object(
                        [
                            "mode": string("Default open.", EgressMode.allCases.map(\.rawValue)),
                            "allow": strings("Allowlist rules, e.g. \"example.com\" or \"preset:packages\"."),
                        ], required: ["mode"], description: "Initial network egress policy."),
                    "wait_seconds": waitSeconds,
                ], required: ["name"]),
            annotations: annotations(readOnly: false, openWorld: true), supportsTasks: true),
        MCPTool(
            name: "vm_import", title: "Import a machine from another app",
            description: """
                Imports a Windows 11 Arm, Linux Arm or macOS VM from another Mac app (folder or disk file) without \
                starting it. Converts disks without modifying the source; the person approves the path. Pass check \
                true to survey without creating.
                """,
            inputSchema: object(
                [
                    "path": string("Absolute Mac path to VM folder or disk (VMDK+VMX, .hdd, config.plist, or Apple VM folder)."),
                    "name": string("Default: from settings or folder name."),
                    "new_identity": boolean("Generate new system UUID / MAC / machine ID; default false."),
                    "system_uuid": string("Windows UUID from Prepare for OSMates if absent in settings."),
                    "user": string("Linux/macOS guest account; default first signed-in."),
                    "other_disks": boolean("Import additional disks; default true."),
                    "cpus": integer("Default: source settings (min 4 for macOS).", 1...32),
                    "memory_gib": integer("Default: source settings.", 1...256),
                    "password": string("Windows/macOS account password, kept in Keychain for vm_sign_in."),
                    "check": boolean("Survey only without creating; default false."),
                    "resume": boolean("Resume interrupted import of name from path; default false."),
                    "wait_seconds": waitSeconds,
                ], required: ["path"]),
            annotations: annotations(readOnly: false), supportsTasks: true),
        MCPTool(
            name: "vm_clone", title: "Clone a virtual machine",
            description: """
                Clones a machine or snapshot without copying disk blocks. Gets a new name, MAC address and identity \
                (unless keep_identifier), clipboard off, muted audio, and no port forwards.
                """,
            inputSchema: object(
                [
                    "source": string("Machine to clone; default agent template."),
                    "snapshot": string("Snapshot of source to clone."),
                    "name": string("Clone name."),
                    "ephemeral": boolean("Delete clone on stop; default false."),
                    "bind_to_session": boolean("Stop clone when MCP session ends; default false."),
                    "keep_identifier": boolean("Keep macOS machine ID (for Xcode UDID; one runs at a time). Default false."),
                    "preset": string(
                        "agent-sandbox: ephemeral, no shares, clipboard off, screen unlocked, restricted egress.",
                        MachinePreset.allCases.map(\.rawValue)),
                    "egress_mode": string("Narrower egress mode than source/sandbox.", ["allowlist", "blocked"]),
                    "force": boolean("Proceed even if it may stall Windows; default false."),
                ], required: ["name"]),
            annotations: annotations(readOnly: false)),
        MCPTool(
            name: "vm_rename", title: "Rename a virtual machine",
            description: """
                Renames a machine: up to 64 characters, no slash or colon. Its host name stays.
                """,
            inputSchema: object(["vm": vm, "name": string("The new name.")], required: ["vm", "name"]),
            annotations: annotations(readOnly: false)),
        MCPTool(
            name: "vm_delete", title: "Delete a virtual machine",
            description: """
                Deletes a stopped machine with its disk and snapshots, or stops and deletes a creation, as a job. A \
                machine that is shutting down is deleted once it has stopped, turned off after 2 minutes and 50 \
                seconds. This cannot be undone.
                """,
            inputSchema: object(["vm": vm, "wait_seconds": waitSeconds], required: ["vm"]),
            annotations: annotations(readOnly: false, destructive: true), supportsTasks: true),
        MCPTool(
            name: "vm_grow_disk", title: "Grow a virtual machine's disk",
            description: """
                Grows a stopped machine's disk to size_gib, as a job; stop it with vm_stop first. A disk only grows: \
                a smaller size is refused. The guest grows its system volume to fill the disk at its next start; \
                until it has, vm_info shows the growth and why it waits, and vm_events says when the volume grew. \
                The same size asks the guest again. Snapshots keep the size they were taken with, which vm_revert \
                and a clone of one give back. It needs room on the Mac for the growth.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "size_gib": integer("The disk's new size.", growthSizes),
                    "wait_seconds": waitSeconds,
                ], required: ["vm", "size_gib"]),
            annotations: annotations(readOnly: false), supportsTasks: true),
        MCPTool(
            name: "vm_start", title: "Start a virtual machine",
            description: """
                Starts a machine (or resumes a suspended one) as a job. Defaults to hidden stealth mode \
                (open_window false) with screen and input active; pass open_window true on a running machine to \
                reveal its window. wait_for agent waits for the guest agent.
                """,
            inputSchema: object(
                [
                    "name": string("Machine name from vm_list."),
                    "wait_for": string("Default running.", MachineReadiness.allCases.map(\.rawValue)),
                    "open_window": boolean("Open or reveal the VM window; default false (hidden stealth mode)."),
                    "network": boolean("false starts once without network device; default true."),
                    "recovery": boolean("Start a stopped macOS machine once in Recovery."),
                    "queue": queue,
                    "wait_seconds": waitSeconds,
                ], required: ["name"]),
            annotations: annotations(readOnly: false), supportsTasks: true),
        MCPTool(
            name: "vm_stop", title: "Shut a virtual machine down",
            description: """
                Asks a guest to shut down and returns at once; forces off after 30s (up to 2h for Windows updates). \
                Ephemeral workspace VMs take their diff on stop. Suspended VMs require discard_memory true.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "force": boolean("Power off immediately without guest shutdown; loses unsaved state."),
                    "discard_memory": boolean("Stop a suspended VM by discarding saved memory; default false."),
                ], required: ["vm"]),
            annotations: annotations(readOnly: false, destructive: true)),
        MCPTool(
            name: "vm_suspend", title: "Suspend a virtual machine",
            description: """
                Saves a running VM's memory and devices to disk and stops it, as a job; vm_start resumes it. Requires \
                VM RAM + 1 GiB free disk space.
                """,
            inputSchema: object(["vm": vm, "wait_seconds": waitSeconds], required: ["vm"]),
            annotations: annotations(readOnly: false), supportsTasks: true),
        MCPTool(
            name: "control_acquire", title: "Take a virtual machine's lease",
            description: """
                Takes or renews the machine's lease (default 30 min), waiting up to wait_seconds if held. First lease \
                of a session snapshots disks. The person can pause control from the window.
                """,
            inputSchema: object(
                [
                    "vm": vm, "minutes": integer("Default 30.", MachineLease.minutes),
                    "wait_seconds": integer("Default 0.", 0...30),
                ], required: ["vm"]),
            annotations: annotations(readOnly: false)),
        MCPTool(
            name: "control_release", title: "Give a virtual machine's lease back",
            description:
                "Ends this session's lease of the machine. Pass show_window true to reveal a hidden VM window to the user.",
            inputSchema: object(
                [
                    "vm": vm,
                    "show_window": boolean("Reveal the VM window to the user on release; default false."),
                ], required: ["vm"]),
            annotations: annotations(readOnly: false)),
        MCPTool(
            name: "vm_sign_in", title: "Sign in to a virtual machine",
            description: """
                Types the account's Keychain password at a macOS or Windows login/lock screen (works while hidden) and \
                verifies sign-in. Passwords never appear in results. Pass locked true on macOS lock screens.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "locked": boolean("Screen shows lock screen (for guests that cannot report lock state); default false."),
                ], required: ["vm"]), annotations: annotations(readOnly: false)),
        MCPTool(
            name: "vm_resize", title: "Resize a virtual machine's display",
            description: """
                Resizes a machine's display in pixels and optional scale (1=100%, 2=200%). Take a new screenshot \
                after resizing for updated coordinates.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "width": integer("Pixels (multiple of 8 on Linux/engine; Windows >= 1024*scale).", 320...8192),
                    "height": integer("Pixels (Windows >= 720*scale).", 320...8192),
                    "scale": integer("Windows/Linux: 1 (100%) or 2 (200%).", 1...2),
                    "display": display,
                ], required: ["vm", "width", "height"]),
            annotations: annotations(readOnly: false)),
        MCPTool(
            name: "vm_apps_only", title: "Show a Windows machine's apps alone",
            description: """
                On, a running Windows machine on the OSMates engine shows each window of its apps as a Mac window of \
                its own, without its desktop; off shows the desktop again. The result says why when it can't.
                """,
            inputSchema: object(
                ["vm": vm, "on": boolean("True for the apps alone, false for the desktop.")], required: ["vm", "on"]),
            annotations: annotations(readOnly: false)),
        MCPTool(
            name: "vm_logs", title: "Read a virtual machine's logs",
            description: """
                Returns the end of a machine's log, or reads forward from offset: console (serial console), worker \
                (what OSMates logged while running it), events, or egress (filter decisions while network access was \
                limited, also by the identifier of a deleted machine), at most 32 KiB.
                """,
            inputSchema: object(
                [
                    "vm": vm, "source": string("Default console.", MachineLogSource.allCases.map(\.rawValue)),
                    "offset": integer("Byte offset to read forward from; omit for the end.", 0...(1 << 53) - 1),
                    "max_bytes": integer("Default 16384.", 1...maximumLog),
                    "wait_seconds": integer("Seconds to wait for new bytes from offset; default 0.", 0...30),
                ], required: ["vm"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "vm_metrics", title: "Read virtual machine metrics",
            description:
                "Returns live CPU, memory, root disk usage, and top processes from a running machine's guest agent.",
            inputSchema: object(["vm": vm], required: ["vm"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "vm_events", title: "List virtual machine events",
            description: """
                Lists machine events oldest first, each numbered: creations, deletions, state changes (including \
                suspended, resumed and discarded suspensions), guest agent connections, updates and timeouts, \
                unresponsive guests, login and lock screens, sign-ins, system prompts such as UAC, missing shares, \
                display resizes, disk compaction, growth and piece counts, network refusals and changes, and USB \
                attaches, detaches and refusals. Up to 100 events a call: pass after for newer events, and \
                wait_seconds to wait.
                """,
            inputSchema: object(
                [
                    "vm": string(
                        "Only this machine's events, by its name or identifier, also once vm_list no longer shows it."),
                    "after": integer("Only events numbered higher.", 0...Int(Int32.max)),
                    "wait_seconds": integer("How long to wait for a new event; default 0.", 0...30),
                ]),
            annotations: annotations(readOnly: true)),
    ]

    private static let snapshotTools: [MCPTool] = [
        MCPTool(
            name: "vm_snapshot", title: "Snapshot a virtual machine",
            description: """
                Snapshots a machine's disk, and its memory with include_memory, so that vm_revert can return to it. \
                Your session's first change of the machine already took one, which undoes your session; take one only \
                of a state you mean to return to. The machine's policy keeps the newest of agents' snapshots, 5 \
                unless the person chose another number, and deletes older ones. A running machine keeps running, on \
                either engine; a suspended one's memory is its suspension's. The memory of a Linux machine whose guest \
                has no driver for its USB controller is refused before anything is saved; the refusal says why.
                """,
            inputSchema: object(
                [
                    "vm": vm, "name": string("Defaults to the time."),
                    "include_memory": boolean("Save memory too, so that reverting resumes the machine; default false."),
                    "force": boolean("Go ahead even if it may stall Windows; default false."),
                    "wait_seconds": waitSeconds,
                ], required: ["vm"]),
            annotations: annotations(readOnly: false), supportsTasks: true),
        MCPTool(
            name: "vm_snapshots", title: "List a virtual machine's snapshots",
            description: """
                Lists a machine's snapshots, oldest first: identifier, name, contents, date, why it was taken and \
                whether it is kept. OSMates takes some itself: before your first change of a machine in this \
                session, before a revert, before its first start on another version of OSMates, and before it \
                installs new Windows drivers. Name a snapshot by its identifier when names repeat.
                """,
            inputSchema: object(["vm": vm], required: ["vm"]), annotations: annotations(readOnly: true)),
        MCPTool(
            name: "vm_revert", title: "Revert a virtual machine to a snapshot",
            description: """
                Returns a machine to a snapshot, as a job. Everything the machine wrote since the snapshot is lost. \
                A running machine is turned off without shutting down, so writes to shared folders it hadn't \
                finished are lost too. A snapshot with memory resumes the machine where it was, with the processors, memory and display it \
                had then. OSMates first snapshots the machine as it is, unless its policy says not to; the result \
                names that snapshot.
                """,
            inputSchema: object(
                ["vm": vm, "snapshot": string("The snapshot's name or identifier."), "wait_seconds": waitSeconds],
                required: ["vm", "snapshot"]),
            annotations: annotations(readOnly: false, destructive: true), supportsTasks: true),
    ]

    private static let commandProperties: [String: JSONValue] = [
        "argv": strings("Program and args without shell; pass [\"sh\", \"-c\", \"...\"] for shell."),
        "user": string("Guest account; default root (Windows: with desktop only)."),
        "cwd": string("Working directory."),
        "env": environment,
        "timeout_seconds": integer("Kill timeout; default 600 (none if background).", 1...3600),
        "desktop": boolean("Run on the signed-in user's desktop; default false."),
        "architecture": string("Binary architecture to run.", ["arm64", "x64"]),
    ]

    private static let guestTools: [MCPTool] = [
        MCPTool(
            name: "vm_exec", title: "Run a program in a virtual machine",
            description: """
                Runs a program in a running machine as a job and returns its exit status and output, up to 16 KiB of \
                each stream; job_output reads the rest. It runs as root unless user names another account, with \
                desktop as the user at the screen, and otherwise in Windows as LocalSystem. With desktop and \
                background it opens an app on the user's desktop that job_cancel ends with what it started. A \
                credential the person granted is in its variable as a placeholder, which OSMates replaces with the \
                value on requests to the credential's hosts; vm_info lists them.
                """,
            inputSchema: object(
                commandProperties.merging([
                    "vm": vm, "stdin": string("Text for standard input."),
                    "background": boolean("Return the job at once, for a server or a build; default false."),
                    "wait_seconds": waitSeconds,
                ]) { _, new in new }, required: ["vm", "argv"]),
            annotations: annotations(readOnly: false, destructive: true, openWorld: true), supportsTasks: true),
        MCPTool(
            name: "vm_read_file", title: "Read a file in a virtual machine",
            description: """
                Reads a file in a running machine from offset, up to max_bytes, in whole characters. Text comes back \
                as text; other bytes as base64. nextOffset is where the next read starts; vm_pull copies larger \
                files and folders to the Mac.
                """,
            inputSchema: object(
                [
                    "vm": vm, "path": string("Absolute path in the guest, such as /etc/hosts or C:\\Windows\\win.ini."),
                    "offset": integer("Where to start, in bytes; default 0.", 0...(1 << 53) - 1),
                    "max_bytes": integer("Default 32768; vm_pull copies more.", 1...maximumFileLimit),
                ], required: ["vm", "path"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "vm_write_file", title: "Write a file in a virtual machine",
            description: """
                Creates or replaces a file in a running machine with content, at most 1 MiB, and verifies it by its \
                SHA-256. In Linux and macOS the file belongs to root unless owner names another account. vm_push \
                copies larger files and folders from the Mac.
                """,
            inputSchema: object(
                [
                    "vm": vm, "path": string("Absolute path in the guest."), "content": string("The file's content."),
                    "encoding": string("How content is written; default utf-8.", ["utf-8", "base64"]),
                    "mode": string("Octal permissions such as 0644 (the default)."),
                    "owner": string("The guest account that owns the file."),
                ], required: ["vm", "path", "content"]),
            annotations: annotations(readOnly: false, destructive: true)),
        MCPTool(
            name: "vm_read_clipboard", title: "Read a virtual machine's clipboard",
            description: """
                Reads the signed-in guest user's clipboard (text up to 32 KiB, scaled image, or file paths; Linux text \
                only). It never reads the Mac's pasteboard, and withholds Mac-pasted or concealed items.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "part": string("Part to read; default all.", ClipboardPart.allCases.map(\.rawValue)),
                    "max_long_edge": maxLongEdge, "format": format,
                ], required: ["vm"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "vm_write_clipboard", title: "Write a virtual machine's clipboard",
            description: """
                Puts text, a PNG image or both on the clipboard of the user signed in at a running Windows, macOS or \
                Linux machine's screen, for a program there to paste; a Linux machine's takes text only. It never \
                touches the Mac's pasteboard; whether the guest's clipboard is shared with the Mac is the person's \
                setting.
                """,
            inputSchema: object(
                [
                    "vm": vm, "text": string("Text to put on the clipboard."),
                    "image": string("A PNG image, in base64."),
                ], required: ["vm"]),
            annotations: annotations(readOnly: false, destructive: true)),
        MCPTool(
            name: "vm_push", title: "Copy from the Mac into a virtual machine",
            description: """
                Copies a file or a folder from this Mac into a running machine, as a job with progress, and verifies \
                a file by its SHA-256. A guest_path that ends with a separator, or is a folder, receives the item \
                under its own name.
                """,
            inputSchema: object(
                [
                    "vm": vm, "host_path": string("An absolute path on this Mac."),
                    "guest_path": string("An absolute path in the guest."),
                    "owner": string("The guest account that owns what is copied; default root."),
                    "wait_seconds": waitSeconds,
                ], required: ["vm", "host_path", "guest_path"]),
            annotations: annotations(readOnly: false, destructive: true), supportsTasks: true),
        MCPTool(
            name: "vm_pull", title: "Copy from a virtual machine to the Mac",
            description: """
                Copies a file or a folder from a running machine to this Mac, as a job with progress, and verifies a \
                file by its SHA-256. A host_path that is a folder receives the item under its own name. What arrives \
                is quarantined, as a download is.
                """,
            inputSchema: object(
                [
                    "vm": vm, "guest_path": string("An absolute path in the guest."),
                    "host_path": string("An absolute path on this Mac."), "wait_seconds": waitSeconds,
                ], required: ["vm", "guest_path", "host_path"]),
            annotations: annotations(readOnly: false, destructive: true), supportsTasks: true),
        MCPTool(
            name: "vm_run", title: "Run a program in a throwaway clone",
            description: """
                Clones a machine (or one of its snapshots), starts the clone, copies files in, runs the program, \
                copies files out whether it succeeded or not, and deletes the clone whatever happens; a clone the \
                person took control of stays until they give it back, close its window or stop it. Returns the \
                exit status and output like vm_exec. With desktop, a clone at its login screen is signed in first with the \
                source's password. The source machine is not changed. A macOS clone waits while two macOS machines \
                run.
                """,
            inputSchema: object(
                commandProperties.merging([
                    "source": string("The machine to clone; default the template for agents."),
                    "snapshot": string("A snapshot of it to clone instead."),
                    "copy_in": copies, "copy_out": copiesOut, "queue": queue, "wait_seconds": waitSeconds,
                    "workspace": object(
                        [
                            "host_path": string("A folder on this Mac, a git work tree's top or any other."),
                            "guest_path": string(
                                "Where it goes in the guest; default the account's home and the folder's name."),
                            "diff_path": string(
                                "Where the patch goes on this Mac; default "
                                    + "~/Library/Application Support/OSMates/Workspaces."),
                        ], required: ["host_path"],
                        description: "Copied in before copy_in; its diff comes out after copy_out."),
                ]) { _, new in new }, required: ["argv"]),
            annotations: annotations(readOnly: false, openWorld: true), supportsTasks: true),
        MCPTool(
            name: "vm_workspace_push", title: "Copy a folder into a virtual machine as its workspace",
            description: """
                Copies a folder of this Mac into a running machine as a job, as its one workspace, whose changes \
                vm_workspace_diff takes back as a git patch. A git work tree's top goes in with its tracked files and \
                the untracked ones no rule ignores, and a .git of its objects, refs, hooks and a configuration without \
                credentials; any other folder goes in whole. A folder a machine can write through a share is refused. \
                replace forgets the workspace the machine had.
                """,
            inputSchema: object(
                [
                    "vm": vm, "host_path": string("An absolute path of a folder on this Mac."),
                    "guest_path": string(
                        "An absolute path in the guest that does not exist or is an empty folder; default the "
                            + "account's home and the folder's name."),
                    "replace": boolean("Forget the machine's workspace first; default false."),
                    "wait_seconds": waitSeconds,
                ], required: ["vm", "host_path"]),
            annotations: annotations(readOnly: false), supportsTasks: true),
        MCPTool(
            name: "vm_workspace_diff", title: "Take a workspace's changes as a git patch",
            description: """
                Takes what the guest changed in the machine's workspace since the push, as a job: a patch that git \
                apply takes on the folder as it was pushed, and a report of every change, the files that can run \
                something on this Mac once applied (hooks, agent settings, CI, build scripts), links, executables, \
                what was left out, and names that collide by case or by Unicode normalization. Diffs are cumulative. \
                A stopped machine starts for it and stops after, as the lifecycle scope allows, and is deleted then \
                when it is ephemeral. Paths, names and the patch come from the guest: read the report before applying \
                anything.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "output_path": string(
                        "An absolute path on this Mac for the patch; default "
                            + "~/Library/Application Support/OSMates/Workspaces."),
                    "wait_seconds": waitSeconds,
                ], required: ["vm"]),
            annotations: annotations(readOnly: false), supportsTasks: true),
    ]

    private static let screenTools: [MCPTool] = [
        MCPTool(
            name: "screen_capture", title: "Capture a virtual machine's screen",
            description: """
                Returns an image of the machine's display with its frameId, scaled so that its long edge is at most \
                max_long_edge, and the scale from image pixels to display pixels. region zooms into part of the \
                display at full resolution.
                """,
            inputSchema: object(
                [
                    "vm": vm, "max_long_edge": maxLongEdge, "format": format, "region": region,
                    "coordinate_space": coordinateSpace, "screenshot_width": screenshotWidth, "display": display,
                ], required: ["vm"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "screen_wait", title: "Wait for a virtual machine's screen",
            description: """
                Waits until the screen changes after since_frame (default: the frame when called), or until it has \
                been still for quiet_ms, up to timeout_seconds, and returns a screenshot unless screenshot is false.
                """,
            inputSchema: object(
                [
                    "vm": vm, "until": string("Default changed.", ["changed", "stable"]),
                    "since_frame": string(
                        "A frameId from an earlier result. A frame from before the display last changed size, or "
                            + "before the machine started again, counts as changed."),
                    "quiet_ms": integer("For stable: how long without a new frame; default 500.", 50...10_000),
                    "timeout_seconds": integer("Default 10.", 0...30), "screenshot": boolean("Default true."),
                    "max_long_edge": maxLongEdge, "format": format, "display": display,
                ], required: ["vm"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "screen_text", title: "Read the text on a virtual machine's screen",
            description: """
                Recognizes the text on the machine's screen on the Mac and returns each line with its box \
                [x0, y0, x1, y1] in coordinate_space, which input_actions takes as is.
                """,
            inputSchema: object(
                [
                    "vm": vm, "region": region, "coordinate_space": coordinateSpace,
                    "screenshot_width": screenshotWidth, "display": display,
                    "min_confidence": ["type": "number", "description": "From 0 to 1; default 0.3."],
                ], required: ["vm"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "input_actions", title: "Use a virtual machine's keyboard and pointer",
            description: """
                Performs keyboard and pointer actions in order, stopping at the first failure. Pass the frameId of the \
                coordinates' screenshot as frame_id. Accepts Anthropic, OpenAI and Gemini action/key names, including \
                IntlBackslash, IntlYen, IntlRo, Lang1, Lang2 (see osmates://guide). Keys go as named, whatever the \
                window's shortcuts; a letter with a modifier follows the guest's layout. Chain clicks, type/paste, keys, \
                wait_ms/wait_screen, and screenshot true in one call.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "actions": [
                        "type": "array", "minItems": 1, "items": actionSchema,
                        "description": .string("Ordered actions (at most 30s of typing per call)."),
                    ],
                    "frame_id": string("Screenshot frameId for pointer coordinates; refused if display resized."),
                    "coordinate_space": coordinateSpace, "screenshot_width": screenshotWidth,
                    "screenshot": boolean("Capture a screenshot after the actions."),
                    "screenshot_after": boolean("Alias of screenshot."),
                    "verify": boolean("Wait up to 1s to verify screen change; default true."),
                    "max_long_edge": maxLongEdge, "format": format, "display": inputDisplay,
                ], required: ["vm", "actions"]),
            annotations: annotations(readOnly: false, destructive: true, openWorld: true)),
        MCPTool(
            name: "type_text", title: "Type text in a virtual machine",
            description: "Types or pastes text into the focused field.",
            inputSchema: object(
                [
                    "vm": vm, "text": string("Text to enter."),
                    "method": string(
                        "auto (default): keys if short/typeable else paste; keys: keystrokes only; paste: clipboard paste.",
                        ["auto", "keys", "paste"]),
                    "submit": boolean("Press Return after text; default false."),
                    "verify": boolean("Wait up to 1s to verify screen change; default true."),
                ], required: ["vm", "text"]),
            annotations: annotations(readOnly: false, destructive: true, openWorld: true)),
    ]

    private static let elementTimeout = integer("Seconds the guest may take; default 5.", 1...20)

    private static let elementTools: [MCPTool] = [
        MCPTool(
            name: "screen_elements", title: "List the controls on a virtual machine's screen",
            description: """
                Lists window controls through UI Automation in Windows, AX in macOS and AT-SPI on a Linux desktop: \
                role, name, value, ref (for element_action), box [x0, y0, x1, y1], states and actions. Fails on UAC \
                or locked screens. macOS asks a person once to allow OSMates Agent; do not click or type into it. \
                GTK 4 and some Wayland desktops lack boxes.
                """,
            inputSchema: object(
                [
                    "vm": vm,
                    "scope": string(
                        "focused (default), screen (all windows), or element (subtree of ref).",
                        ["focused", "screen", "element"]),
                    "ref": string("Target ref for scope element."),
                    "max_depth": integer("Default 30 (3 for skeleton, max 99).", 1...100),
                    "max_elements": integer("Max elements walked; default 500.", 1...2000),
                    "include_offscreen": boolean("Include offscreen elements; default false."),
                    "mode": string(
                        "interactive (default): actionable/focused controls; full: all elements; skeleton: shallow outline.",
                        AccessibilityReadMode.allCases.map(\.rawValue)),
                    "since": string("Prior readId for incremental diff (omit scope/mode/limits)."),
                    "coordinate_space": coordinateSpace, "screenshot_width": screenshotWidth,
                    "timeout_seconds": elementTimeout,
                ], required: ["vm"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "element_action", title: "Act on a control of a virtual machine",
            description: """
                Acts on a control ref from screen_elements through UI Automation in Windows, AX in macOS and AT-SPI on \
                a Linux desktop (invoke, toggle, expand, collapse, select, set_value, focus, scroll_into_view).
                """,
            inputSchema: object(
                [
                    "vm": vm, "ref": string("Ref from screen_elements."),
                    "action": string("Action to perform.", ElementActionKind.allCases.map(\.toolName)),
                    "value": string("Text or number for set_value."),
                    "coordinate_space": coordinateSpace, "screenshot_width": screenshotWidth,
                    "timeout_seconds": elementTimeout,
                ], required: ["vm", "ref", "action"]),
            annotations: annotations(readOnly: false, destructive: true, openWorld: true)),
    ]

    private static let jobTools: [MCPTool] = [
        MCPTool(
            name: "job_status", title: "Follow a job",
            description: """
                Reports a job's state and progress, waiting up to wait_seconds for it to end, and returns its result \
                once it has. Jobs are kept for an hour after they end.
                """,
            inputSchema: object(
                [
                    "job": string("The job's id, such as job-1a2b3c4d5e6f."),
                    "wait_seconds": integer("Default 0.", 0...30),
                ],
                required: ["job"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "job_output", title: "Read a job's output",
            description: """
                Reads a program's standard output or error from a job, from offset, while it runs or after it ended, \
                in whole characters; nextOffset is where the next read starts, and any offset can be read again. \
                wait_seconds waits for output that has not come yet.
                """,
            inputSchema: object(
                [
                    "job": string("The job's id."), "stream": string("Default stdout.", ["stdout", "stderr"]),
                    "offset": integer("Default 0.", 0...Int(Int32.max)),
                    "max_bytes": integer("Default 32768.", 1...outputLimit),
                    "wait_seconds": integer("Default 0.", 0...30),
                ], required: ["job"]),
            annotations: annotations(readOnly: true)),
        MCPTool(
            name: "job_cancel", title: "Cancel a job",
            description: "Stops a job; a program it runs is killed.",
            inputSchema: object(["job": string("The job's id.")], required: ["job"]),
            annotations: annotations(readOnly: false, destructive: true)),
    ]

    private static let point: JSONValue = [
        "type": "array", "items": ["type": "number"], "minItems": 2, "maxItems": 2, "description": "[x, y]",
    ]

    private static let actionSchema: JSONValue = object(
        [
            "action": string("Action name (see osmates://guide).", InputVocabulary.actions),
            "text": string("Text, key combo (ctrl+c), or held modifiers."),
            "coordinate": point, "start_coordinate": point,
            "x": ["type": "number"], "y": ["type": "number"],
            "start_x": ["type": "number"], "start_y": ["type": "number"],
            "end_x": ["type": "number"], "end_y": ["type": "number"],
            "destination_x": ["type": "number"], "destination_y": ["type": "number"],
            "path": [
                "type": "array",
                "items": object(["x": ["type": "number"], "y": ["type": "number"]], required: ["x", "y"]),
            ],
            "button": string("Default left (back/forward Windows only).", ["left", "right", "wheel", "middle", "back", "forward"]),
            "keys": strings("Keys or held modifiers."),
            "key": string("One key."),
            "repeat": integer("Repeat count; default 1.", 1...100),
            "scroll_direction": string("Direction.", ["up", "down", "left", "right"]),
            "direction": string("Direction.", ["up", "down", "left", "right"]),
            "scroll_amount": integer("Wheel notches.", 1...1000),
            "scroll_x": ["type": "number", "description": "Pixels right (100 = 1 notch)."],
            "scroll_y": ["type": "number", "description": "Pixels down (100 = 1 notch)."],
            "magnitude_in_pixels": ["type": "number"], "magnitude": ["type": "number"],
            "duration": ["type": "number", "description": "Seconds (max 300)."],
            "seconds": ["type": "number"],
            "ms": integer("Milliseconds for wait_ms.", 0...300_000),
            "until": string("For wait_screen; default changed.", ["changed", "stable"]),
            "quiet_ms": integer("For wait_screen stable; default 500.", 50...10_000),
            "timeout_seconds": integer("For wait_screen; default 5.", 0...30),
            "press_enter": boolean("Press Return after typing."),
            "clear_before_typing": boolean("Select and delete first."),
            "region": region,
            "display": integer("Action display; default call's.", 0...(DisplaySpec.counts.upperBound - 1)),
            "to_display": integer("Drag end display.", 0...(DisplaySpec.counts.upperBound - 1)),
        ], required: ["action"])
}
