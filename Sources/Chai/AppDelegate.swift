// SPDX-License-Identifier: GPL-3.0-only
//
// Chai - Don't let your Mac fall asleep, like a sir
// Copyright (C) 2026 Chai authors
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, version 3 of the License.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

import AppKit
import ServiceManagement
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  let appState = AppState()

  private var statusItem: NSStatusItem!
  private let statusMenu = NSMenu(title: "Chai")
  private var activationItems: [(item: NSMenuItem, spec: ActivationSpec)] = []
  private let disableAfterSuspendItem = NSMenuItem(
    title: "Disable After Suspend", action: #selector(disableAfterSuspendAction), keyEquivalent: "")
  private let launchAtLoginItem = NSMenuItem(
    title: "Launch at Login", action: #selector(launchAtLoginAction), keyEquivalent: "")

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSWorkspace.shared.notificationCenter.addObserver(
      self,
      selector: #selector(receiveDidWakeNotification),
      name: NSWorkspace.didWakeNotification,
      object: nil
    )

    initStatusItem()
    initMenu()
    updateUi()
  }

  func applicationWillTerminate(_ notification: Notification) {
    NSWorkspace.shared.notificationCenter.removeObserver(self)
  }

  // MARK: - UI

  private func initStatusItem() {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    statusItem.button?.target = self
    statusItem.button?.action = #selector(statusItemClicked)
    statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseDown])
  }

  private func initMenu() {
    statusMenu.delegate = self

    let headerItem = NSMenuItem(title: "Keep This Mac Awake", action: nil, keyEquivalent: "")
    headerItem.isEnabled = false
    statusMenu.addItem(headerItem)
    statusMenu.addItem(NSMenuItem.separator())

    for specCase in ActivationSpecs.allCases {
      let spec = specCase.spec
      let item = NSMenuItem(
        title: spec.title, action: #selector(activationItemAction(_:)), keyEquivalent: spec.label)
      item.keyEquivalentModifierMask = []
      item.target = self
      activationItems.append((item, spec))
      statusMenu.addItem(item)
    }

    statusMenu.addItem(NSMenuItem.separator())

    let preferencesItem = NSMenuItem(title: "Preferences", action: nil, keyEquivalent: "")
    preferencesItem.submenu = NSMenu(title: "Preferences")
    disableAfterSuspendItem.target = self
    preferencesItem.submenu?.addItem(disableAfterSuspendItem)
    statusMenu.addItem(preferencesItem)

    statusMenu.addItem(NSMenuItem.separator())

    launchAtLoginItem.target = self
    statusMenu.addItem(launchAtLoginItem)

    let quitItem = NSMenuItem(
      title: "Quit Chai", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    statusMenu.addItem(quitItem)
  }

  private func updateUi() {
    let image = NSImage(named: appState.isActive ? "Mug" : "Mug-Empty")
    image?.isTemplate = true
    statusItem.button?.image = image

    for (item, spec) in activationItems {
      item.state = appState.activeSpec == spec ? .on : .off
    }

    disableAfterSuspendItem.state = appState.isDisableAfterSuspendEnabled ? .on : .off
    launchAtLoginItem.state = appState.isLoginItemEnabled ? .on : .off
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    updateUi()
  }

  @objc private func statusItemClicked() {
    guard let event = NSApp.currentEvent else { return }

    let isMenuClick =
      event.type == .rightMouseDown
      || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

    if isMenuClick {
      // Temporarily attach the menu so it is shown anchored to the status item, then detach it so
      // left clicks keep reaching the button action.
      statusItem.menu = statusMenu
      statusItem.button?.performClick(nil)
      statusItem.menu = nil
    } else if event.type == .leftMouseUp {
      toggle()
    }
  }

  @objc private func activationItemAction(_ sender: NSMenuItem) {
    guard let spec = activationItems.first(where: { $0.item === sender })?.spec else { return }
    activate(spec: spec)
  }

  @objc private func disableAfterSuspendAction() {
    toggleDisableAfterSuspend()
  }

  @objc private func launchAtLoginAction() {
    toggleLaunchAtLogin()
  }

  @objc private func receiveDidWakeNotification() {
    guard appState.isDisableAfterSuspendEnabled else { return }
    os_log("System wakeup detected, disabling according to config")
    deactivate()
  }

  // MARK: - Actions

  func toggle() {
    if appState.isActive {
      deactivate()
    } else {
      activate(spec: ActivationSpecs.forever.spec)
    }
  }

  func activate(spec: ActivationSpec) {
    // If already active with the same spec, toggle off
    if appState.isActive && appState.activeSpec == spec {
      deactivate()
      return
    }

    // Deactivate any existing assertion first
    deactivate()

    appState.powerAssertion = PowerAssertion(named: "Brewing Tea")

    if spec.timeInterval > 0 {
      os_log("Scheduling deactivation in %f seconds", spec.timeInterval)
      appState.deactivationTask = Task { @MainActor in
        try? await Task.sleep(for: .seconds(spec.timeInterval))
        guard !Task.isCancelled else { return }
        os_log("Timer fired, deactivating")
        self.deactivate()
      }
    }

    appState.activate(spec: spec)
    updateUi()
    os_log("Activated")
  }

  func deactivate() {
    appState.powerAssertion = nil
    appState.deactivationTask?.cancel()
    appState.deactivationTask = nil
    appState.deactivate()
    updateUi()
    os_log("Deactivated")
  }

  func toggleDisableAfterSuspend() {
    appState.setDisableAfterSuspend(!appState.isDisableAfterSuspendEnabled)
    updateUi()
  }

  func toggleLaunchAtLogin() {
    let newState = !appState.isLoginItemEnabled

    do {
      if newState {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      os_log("Failed to update login item: %{public}@", error.localizedDescription)
      return
    }

    appState.setLoginItemEnabled(newState)
    updateUi()
    os_log("Launch at login: %{public}s", newState ? "enabled" : "disabled")
  }
}
