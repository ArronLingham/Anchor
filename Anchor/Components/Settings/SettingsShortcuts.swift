/*
 * Anchor
 * Derived from Atoll (DynamicIsland), itself derived from boring.notch.
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import AppKit
import AVFoundation
import Combine
import Defaults
import EventKit
import KeyboardShortcuts
import LaunchAtLogin
import LottieUI
import Sparkle
import SwiftUI
import SwiftUIIntrospect
import UniformTypeIdentifiers

// Extracted from SettingsView.swift, originally created by
// Richard Kunkli on 07/08/2024. Behaviour unchanged.

struct Shortcuts: View {
    @Default(.enableTimerFeature) var enableTimerFeature
    @Default(.enableClipboardManager) var enableClipboardManager
    @Default(.enableShortcuts) var enableShortcuts

    private func highlightID(_ title: String) -> String {
        SettingsTab.shortcuts.highlightID(for: title)
    }

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .enableShortcuts) {
                    Text("Enable global keyboard shortcuts")
                }
                .settingsHighlight(id: highlightID("Enable global keyboard shortcuts"))
            } header: {
                Text("General")
            } footer: {
                Text("When disabled, all keyboard shortcuts will be inactive. You can still use the UI controls.")
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(.secondary)
                    .font(.caption)
            }

            if enableShortcuts {
                Section {
                    KeyboardShortcuts.Recorder("Toggle Sneak Peek:", name: .toggleSneakPeek)
                        .disabled(!enableShortcuts)
                } header: {
                    Text("Media")
                } footer: {
                    Text("Sneak Peek shows the media title and artist under the notch for a few seconds.")
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }

                Section {
                    KeyboardShortcuts.Recorder("Open dashboard:", name: .toggleDashboard)
                    KeyboardShortcuts.Recorder("Toggle Notch Open:", name: .toggleNotchOpen)
                        .disabled(!enableShortcuts)
                } header: {
                    Text("Navigation")
                } footer: {
                    Text("Toggle the Dynamic Island open or closed from anywhere.")
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }

                Section {
                    KeyboardShortcuts.Recorder("Toggle external monitors", name: .toggleExternalMonitors)
                        .settingsHighlight(id: highlightID("Toggle external monitors"))
                    KeyboardShortcuts.Recorder("Toggle built-in display blackout", name: .toggleBuiltInDisplayBlackout)
                        .settingsHighlight(id: highlightID("Toggle built-in display blackout"))
                } header: {
                    Text("Monitors")
                }

                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            KeyboardShortcuts.Recorder("Start Demo Timer:", name: .startDemoTimer)
                                .disabled(!enableShortcuts || !enableTimerFeature)
                            if !enableTimerFeature {
                                Text("Timer feature is disabled")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 2)
                            }
                        }
                        Spacer()
                    }
                } header: {
                    Text("Timer")
                } footer: {
                    Text("Starts a 5-minute demo timer to test the timer live activity feature. Only works when timer feature is enabled.")
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }

                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            KeyboardShortcuts.Recorder("Clipboard History:", name: .clipboardHistoryPanel)
                            KeyboardShortcuts.Recorder("Paste as plain text:", name: .pastePlainText)
                            KeyboardShortcuts.Recorder("Clean link on clipboard:", name: .cleanClipboardURL)
                            KeyboardShortcuts.Recorder("Pick a colour:", name: .pickColor)
                            KeyboardShortcuts.Recorder("Keep the notch open:", name: .togglePinNotch)
                            KeyboardShortcuts.Recorder("Next output device:", name: .cycleOutputDevice)
                            KeyboardShortcuts.Recorder("Previous output device:", name: .cycleOutputDeviceReverse)
                            KeyboardShortcuts.Recorder("Mute all microphones:", name: .toggleMuteAllInputs)
                        }


                        Spacer()
                    }
                } header: {
                    Text("Clipboard")
                } footer: {
                    Text("Opens the clipboard history panel. Default is Cmd+Shift+V (similar to Windows+V on PC). Only works when clipboard feature is enabled.")
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }

                Section {
                            KeyboardShortcuts.Recorder("Left half:", name: .snapLeft)
                            KeyboardShortcuts.Recorder("Right half:", name: .snapRight)
                            KeyboardShortcuts.Recorder("Top half:", name: .snapTopHalf)
                            KeyboardShortcuts.Recorder("Bottom half:", name: .snapBottomHalf)
                            KeyboardShortcuts.Recorder("Left third:", name: .snapLeftThird)
                            KeyboardShortcuts.Recorder("Centre third:", name: .snapCentreThird)
                            KeyboardShortcuts.Recorder("Right third:", name: .snapRightThird)
                            KeyboardShortcuts.Recorder("Top left:", name: .snapTopLeft)
                            KeyboardShortcuts.Recorder("Top right:", name: .snapTopRight)
                            KeyboardShortcuts.Recorder("Bottom left:", name: .snapBottomLeft)
                            KeyboardShortcuts.Recorder("Bottom right:", name: .snapBottomRight)
                            KeyboardShortcuts.Recorder("Maximize:", name: .snapMaximize)
                            KeyboardShortcuts.Recorder("Maximize with margin:", name: .snapMaximizeMargin)
                            KeyboardShortcuts.Recorder("Centre:", name: .snapCentre)
                                .disabled(!enableShortcuts || !enableClipboardManager)
                            if !enableClipboardManager {
                                Text("Clipboard feature is disabled")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 2)
                            }
                        } header: {
                    Text("Window arrangement")
                } footer: {
                    Text("Arrange the active window without leaving the keyboard.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            KeyboardShortcuts.Recorder("Open launcher:", name: .toggleLauncher)
                                .disabled(!enableShortcuts || !Defaults[.enableLauncher])
                            if !Defaults[.enableLauncher] {
                                Text("Launcher is disabled")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 2)
                            }
                        }
                        Spacer()
                    }
                } header: {
                    Text("Launcher")
                } footer: {
                    Text("Opens a search panel for launching applications. Default is Option+Space.")
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }

                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            KeyboardShortcuts.Recorder("Push-to-talk dictation:", name: .pushToTalkDictation)
                                .disabled(!enableShortcuts || !Defaults[.enableDictation])
                            if !Defaults[.enableDictation] {
                                Text("Dictation is disabled")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 2)
                            }
                        }
                        Spacer()
                    }
                } header: {
                    Text("Dictation")
                } footer: {
                    Text("Hold to dictate, release to paste the transcript into the focused app. Default is Cmd+Shift+D. Transcription runs entirely on-device.")
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }

                Section {
                    HStack {
                        VStack(alignment: .leading) {
                            KeyboardShortcuts.Recorder("Toggle Terminal Tab:", name: .toggleTerminalTab)
                                .disabled(!enableShortcuts || !Defaults[.enableTerminalFeature])
                            if !Defaults[.enableTerminalFeature] {
                                Text("Terminal feature is disabled")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 2)
                            }
                        }
                        Spacer()
                    }
                } header: {
                    Text("Terminal")
                } footer: {
                    Text("Opens the terminal tab in the notch. Default is Ctrl+`. Only works when terminal feature is enabled.")
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
            } else {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Keyboard shortcuts are disabled")
                            .font(.headline)
                            .foregroundStyle(.secondary)

                        Text("Enable global keyboard shortcuts above to customize your shortcuts.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            }
        }
        .navigationTitle("Shortcuts")
    }
}
