// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

/// The run loop that serves the event taps standing in the path of ordinary
/// clicks and wheel events.
///
/// An active tap holds each event it asked for until its callback returns, so a
/// tap served by the main run loop makes every click in every app wait for
/// whatever this app happens to be drawing, reading or asking Accessibility at
/// that moment. Under a full-screen game that shows up as clicks arriving late
/// and, when the wait crosses the system's limit, as events the window server
/// drops on its way to disabling the tap.
///
/// This thread does nothing else: no UI, no timers, no Accessibility. A tap
/// served here answers as soon as the event arrives, whatever the rest of the
/// app is doing.
enum PointerTapRunLoop {
    /// The callback belongs to one port. Core Graphics holds an unretained
    /// context, so the queued removal retains it until invalidation.
    final class Registration {
        typealias Callback = (Registration, CGEventType, CGEvent) -> Unmanaged<CGEvent>?
        private let callback: Callback
        private let lock = NSLock()
        private var retired = false
        private var attached = false
        private var port: CFMachPort?
        private var source: CFRunLoopSource?

        init?(at location: CGEventTapLocation, place: CGEventTapPlacement,
              events: CGEventMask, callback: @escaping Callback) {
            self.callback = callback
            guard let port = CGEvent.tapCreate(
                tap: location, place: place, options: .defaultTap, eventsOfInterest: events,
                callback: { _, type, event, info in
                    guard let info else { return Unmanaged.passUnretained(event) }
                    let registration = Unmanaged<Registration>.fromOpaque(info).takeUnretainedValue()
                    return registration.callback(registration, type, event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else { return nil }
            CGEvent.tapEnable(tap: port, enable: false)
            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
                CFMachPortInvalidate(port)
                return nil
            }
            self.port = port
            self.source = source
        }

        func attach() {
            PointerTapRunLoop.enqueue { [self] in
                lock.withLock {
                    guard !retired, let port, let source else { return }
                    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
                    attached = true
                    CGEvent.tapEnable(tap: port, enable: true)
                }
            }
        }

        func reenable() {
            lock.withLock {
                guard attached, !retired, let port else { return }
                CGEvent.tapEnable(tap: port, enable: true)
            }
        }

        /// Detach on the pointer thread, after its current callback returns.
        /// A subsequent attachment is queued after this cleanup.
        func retire(then cleanup: (() -> Void)? = nil) {
            lock.withLock {
                retired = true
                if let port { CGEvent.tapEnable(tap: port, enable: false) }
            }
            PointerTapRunLoop.enqueue { [self] in
                if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes) }
                if let port { CFMachPortInvalidate(port) }
                cleanup?()
            }
        }
    }

    private static func enqueue(_ work: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
            work()
        }
        CFRunLoopWakeUp(runLoop)
    }

    /// Built on first use: a feature that never runs never starts the thread.
    private static let runLoop: CFRunLoop = {
        var started: CFRunLoop?
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            started = CFRunLoopGetCurrent()
            // A run loop with no source of its own returns immediately; this
            // port is never signalled and exists only to keep it alive.
            RunLoop.current.add(NSMachPort(), forMode: .common)
            ready.signal()
            while true {
                CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, false)
            }
        }
        thread.name = "Anchor Pointer Input"
        thread.qualityOfService = .userInteractive
        thread.start()
        // The wait orders the write above against the read below.
        ready.wait()
        return started!
    }()
}
