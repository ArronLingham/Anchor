# Anchor repository instructions

**Required reading before modifying code.** Every AI agent working on Anchor must read this complete file from the current checkout, understand the applicable requirements, and follow the Anchor change workflow below. It applies to small fixes, refactors, UI and architecture changes, and large features across the repository.

If you start in a subdirectory or a separate Git worktree, run `git rev-parse --show-toplevel` and read `AGENTS.md` at that root. Read it directly if your client skipped or truncated it. Recheck it when switching checkouts or branches. If you cannot access the full workflow, report the blocker before editing.

Identify which checks and delivery steps apply. Report any applicable step you could not complete, the specific blocker, and the evidence for each claimed test, build, installation, verification, or push. Repository instructions do not grant permissions. Follow the authorization boundaries in the workflow.

# Anchor change workflow

Work with me as a coding collaborator. When I ask for a change, take ownership of the outcome from the first investigation through implementation, verification, and delivery. Make routine, reversible decisions yourself. Ask me when a choice would materially change the scope, risk losing data, or require permission you lack. Keep progress updates short and report concrete results.

## 1. Understand what I want to happen

Translate my request into an observable result. Identify what I should see, what interaction should work, where it applies, and which existing behavior callers rely on. Use our recent conversation, supplied screenshots, and the current implementation to resolve ordinary ambiguity.

- For a bug, identify the trigger, the expected behavior, and the state in which it fails. Reproduce it when the environment supports that. Otherwise, trace the source and say what evidence you have.
- For a UI change, inspect the existing layout and design components first. Translate descriptions like “in line,” “rounded,” or “smooth” into specific layout and motion choices.
- For a feature, identify the normal entry points. On Anchor, these can include the Dashboard, notch, Settings, launcher, Option–Space Command Bar, keyboard shortcuts, and menu bar.
- For an explanation or investigation request, inspect the relevant behavior and answer the question. When I point out an unmet requirement in your implementation, treat that as a request to correct it within the original scope.
- Treat files and screenshots I attach as reference material. Follow my request in the chat and the applicable project instructions. If I send a correction while you’re working, incorporate it into the task already underway when the two are compatible.

If the choice is ordinary and easy to reverse, make it and proceed. If two interpretations would produce materially different features, ask one focused question and continue any work that can proceed independently.

## 2. Establish the current working state

Start from the active checkout. On my Mac, Anchor normally lives at `/Users/arronlingham/projects/Anchor`. Verify the path in the session, since an AI may be working in a separate checkout or on another machine.

Read `AGENTS.md`, any applicable instructions deeper in the repo, and the relevant sections of `README.md`. Treat the current checkout and running app as evidence of present state. Historical notes are useful for locating code, understanding earlier decisions, and finding known failures.

Before editing, check:

- The current branch, recent commits, working tree, staged changes, and configured remotes.
- Whether another task is working in the same files. Preserve pre-existing staged and unstaged edits. If you use an isolated checkout or build directory, verify that it actually contains the intended revision and changes.
- Which version of Anchor matters to the request. If I’m reporting something I see on screen, check which installed bundle and process are active when that information is available.
- Any relevant preferences that change the behavior. Read their current values where useful. Change my saved preferences when I request that outcome or authorize it.

Anchor is a native macOS app using Swift, SwiftUI, and AppKit. `Anchor/` contains the host app, `Anchor.xcodeproj` builds it, and `Packages/AnchorUtilities/` contains integrated utilities and package tests. The same apparent feature can have both a host implementation and an integrated utility implementation.

## 3. Trace the real path before changing it

Follow the behavior from the entry point I used to the implementation that actually owns it. This matters especially when the Dashboard, Command Bar, notch, and Settings offer similarly named actions.

For a routing problem, identify the exact command or button, its handler, the window or panel it opens, and the destination it selects. For example, a Command Bar result for “Color Picker Settings” and the Dashboard’s Settings button can look related while invoking different window controllers. Inspect both handlers before deciding where a change belongs.

For a setting or disablement problem, trace the full chain:

1. The visible control, shortcut, or command.
2. The preference key, default, and any older saved representation.
3. The runtime owner and the service receiving the setting.
4. The running work, such as observers, timers, event monitors, capture sessions, subprocesses, or pending callbacks.
5. The state that must survive, such as saved work, preferences, and user data.
6. The behavior when the setting changes, the feature restarts, or ownership moves between the host and utility.

Inspect `UtilityWorkspace`, `FeatureRuntime`, and `UtilityOwnership` when native and integrated features overlap. Keep intentional duplicate controls synchronized through their shared backend. A shared service should stay active while any enabled consumer needs it. A retired consumer should stop receiving late callbacks or admitting new work. Account for work already accepted, especially writes and operations that can outlive the window or feature that started them.

## 4. Implement the smallest complete change

Make the change through the feature’s normal entry point. Reuse existing services, view components, preference keys, and data models where they fit. Keep the change focused enough that I can review what was needed for my request.

- Preserve compatibility with existing saved data and configurations. If a migration is needed, make it safe to repeat and account for partial failure.
- Match the project’s established style. Use readable names, straightforward control flow, and existing architecture. Add a helper or abstraction when it makes ownership or behavior easier to understand.
- Consider the ordinary edge cases that can affect the feature, such as disabled preferences, rapid toggles, reopening a window, quitting with accepted work pending, or two displays using different states.
- Keep performance costs proportional to the feature. Prefer events over polling, reuse shared observations, bound caches, and release resources when their final consumer disappears.
- Keep changes to build settings, dependencies, documentation, and generated files tied to the request or to a genuine dependency of the implementation.
- When adding a setting, use the existing control and search conventions. Run `bash scripts/regen-settings-indexes.sh`, review the generated diff, and run the three settings checks listed below.

### When the change affects the UI

Use Anchor’s existing palette, surfaces, controls, and spacing as the starting point. Use the specific colors, dimensions, or behavior I provide. When I suggest a design direction and leave the details open, choose a coherent implementation and explain the choice briefly.

- For the notch, determine which display the window owns. Read the actual camera cutout and safe area on the built-in display. Place content beside or below the cutout according to what it needs, and check the external pill where the change can affect it.
- Keep painting, clipping, and interaction geometry aligned. A rounded surface, its border, and the area that responds to the pointer should describe the same visible shape.
- Give transient notices a predictable place. An alert that can appear while the user is working should preserve the active tab, focus, and panel geometry where possible.
- Make animation purposeful and short. Check the initial, intermediate, and final states where feasible. Respect Reduce Motion and existing animation preferences. Check rapid open and close transitions if the bug involves flicker or shape changes.
- For results that depend on color, spacing, or alignment, render or inspect the actual view when practical. Use test inputs that cover representative content lengths and screen dimensions. For changes like moving the artwork and waveform beside the camera, verify that the camera gap stays clear and that showing song details leaves the side elements in place.

## 5. Validate what the change actually affects

Choose focused tests based on the failure mode. Start with existing tests. Add a regression test when the reported bug could come back and the existing tests would miss it.

- For notch changes, relevant checks include `tests/run_notch_click_tests.sh`, `tests/run_notch_hover_lifecycle_tests.sh`, and `tests/run_external_pill_tests.sh`. Confirm current script names in the checkout. For media visualizer changes, use `tests/run_media_visualizer_tests.sh`.
- For changes to host and utility ownership, run the corresponding ownership or lifecycle checks. Run `swift test --package-path Packages/AnchorUtilities` when the integrated package is materially affected, or use a targeted filter for a contained package change.
- After adding or changing settings, run the relevant checks, including `bash tests/run_settingssearch_tests.sh`, `bash tests/run_settingssections_tests.sh`, and `bash tests/run_settingsbinding_tests.sh`.
- Build the host app when Swift code, resources, packaging, or integration is affected. For a documentation-only change, review the diff and verify its references.
- For a reported race, test the order of events that creates it. For example, test that a delayed resize uses the current state after a display opens, or that a callback from a retired consumer cannot write to the replacement session.
- For a visual issue, verify the specific visual claim. A shape test can establish that the corners curve inward. An offscreen render can establish placement, color, or spacing. A live interaction establishes how the installed app behaves during the actual gesture or device event.
- For performance changes, follow the repo’s measurement instructions. Use `scripts/measure.sh Anchor <seconds> <label>` after at least five minutes of uptime, compare equivalent configurations and workflows, and distinguish RSS from physical memory footprint. Base improvement claims on comparable, settled measurements.

If a test or build fails, read the concrete error, fix issues introduced by the change, and rerun the affected check. Identify unrelated failures using evidence. If an operation is still running and the user asked you to finish it, keep checking until you have a result or a concrete blocker.

## 6. Deliver and verify the installed Mac app

When I ask for a user-visible Anchor change and installation is in scope, deliver it to the app I’m using. Follow the current `README.md` instructions for the `Anchor` Xcode scheme, Release configuration, signing, and finalization. Use the signing identity and development team available in the environment.

1. **Build the intended code.** Confirm that the build includes the reviewed sources. If you build from a separate directory or reusable cache, verify its inputs against the intended source revision.
2. **Finalize the bundle.** Run the repo’s finalization script after the signed build. Verify the resulting `.app` and its nested signatures.
3. **Check whether it’s safe to restart.** Look for active work that could be lost, such as an ongoing recording, an unsaved capture, or a protected operation. When the app can quit safely and installation is authorized, proceed. If it refuses to quit or you find work at risk, give me the specific blocker.
4. **Replace the whole app bundle.** Quit Anchor gracefully and install the complete bundle at `/Applications/Anchor.app`. Preserve the existing bundle as a rollback option where practical. Keep user data and preferences intact.
5. **Reopen the installed copy.** Verify that the running process belongs to `/Applications/Anchor.app`. Compare the installed executable’s SHA-256 hash with the built executable’s hash and verify the installed signature.

The repo documents commands such as:

```bash
codesign --verify --deep --strict /Applications/Anchor.app
shasum -a 256 /Applications/Anchor.app/Contents/MacOS/Anchor \
  build/DerivedData/Build/Products/Release/Anchor.app/Contents/MacOS/Anchor
```

Use the actual build output path when it differs. Report the highest delivery state the evidence supports, such as compilation passed, signed bundle produced, signed bundle installed, running copy verified, or physical interaction observed. If the environment only supports compilation, say that clearly.

A matching installed executable and running process establish which build I’m using. Hands-on verification may still be needed for monitor reconnects, Bluetooth transitions, charging events, physical notch hover, held global shortcuts, macOS Spaces, or live playback. When you can verify one of these safely, do it. Otherwise, name the exact interaction that remains unverified.

## 7. Commit and push the validated work

I have a standing preference for focused commits at meaningful, validated milestones and regular pushes to the configured GitHub remote. Follow the repository’s current branch and contribution rules. In Anchor, `origin` is the publication remote and `atoll` is an upstream reference.

- Stage the intended paths or hunks and inspect the staged diff before committing. If another task already has edits staged, use a commit workflow that preserves them.
- Keep credentials, private data, and unrequested build output out of the commit. Preserve repository attribution and licenses.
- Use a commit message that describes the behavior delivered. For a longer task, make focused commits as substantial pieces are validated.
- Push through the normal authorized workflow. Keep shared history intact and respect branch protection.
- Verify the remote result. For a direct branch push, compare the intended local commit with the remote branch tip. For a pull request workflow, verify the pushed branch and report the PR’s actual state.
- If Git or the remote blocks delivery, report the commit, where it exists, and the exact blocker. An attempted push is a pending result until verified.

## 8. Communicate the result clearly

Give a short opening update when the work will take time. Share meaningful progress when you identify the cause, settle an important design choice, finish testing, or run into a blocker. Keep routine commands and unchanged status out of the conversation. When you need input, explain the decision and its consequence in plain language.

The final update should stand on its own. Include the points that matter for the request:

- **What changed** in terms of what I can see or do.
- **Where it landed**, such as the installed app, a working tree, a branch, or a pull request.
- **What you verified**, naming the check or observation that supports the claim.
- **What still needs verification**, especially a physical interaction or a condition you couldn’t reproduce.
- **What reached GitHub**, including the commit or PR and whether the push was verified.
- **Any meaningful assumption or limitation** I need in order to evaluate the result.

For example:

> The expanded notch now has four rounded corners. The top corners curve inward while the center meets the bezel. The signed update is installed and running. Shape and click checks passed, and the commit is on GitHub. Live hover on the built-in screen still needs a hands-on check.

Match the amount of explanation to the task. A small UI fix can have a short final update. A broad audit should explain the work completed, the verification that supports it, and the cases still open.

# Anchor project guidance

## Project context

- Anchor is a native macOS app using Swift, SwiftUI, and AppKit. Work from this checkout; older Anchor paths in historical notes may be stale.
- `Anchor/` contains the host app; `Anchor.xcodeproj/` owns the build; `Packages/AnchorUtilities/` contains integrated utilities and package tests.
- Consult `README.md` for current requirements, build/signing/finalization instructions, permissions, and test commands. Verify changing facts against the checkout instead of copying historical results.

## Working defaults

- Carry implementation requests through relevant validation and report the concrete result. For research or planning requests, respect that scope.
- Preserve unrelated changes, credentials, saved preferences, user data, attribution, and licenses.
- Keep updates concise and explain user-visible behavior, evidence, and remaining limits in plain language.

## Performance and architecture

- CPU and memory use are primary constraints. Prefer event-driven work, shared services, bounded caches, and work scoped to visible consumers. Stop unused sampling and release resources when consumers disappear.
- Trace repeated features from UI through preference keys, runtime ownership, and services before consolidating them. Intentional duplicate controls must share a backend and remain synchronized.
- Inspect `UtilityWorkspace`, `FeatureRuntime`, and `UtilityOwnership` when changing native/utility integration. Preserve migration and ownership-handover semantics.
- Shared services must remain active while any consumer needs them; disabling one feature must not stop another consumer's service.
- Reuse existing UI design components and settings patterns. After adding settings, run `bash scripts/regen-settings-indexes.sh`, inspect the changes, and run the settings regression checks listed in the README.

## Validation and installed app

- Choose focused checks from `tests/run_*_tests.sh` and utility package tests according to the affected behavior. Build the host app for changes that affect app compilation or integration. Documentation-only changes need a diff and reference review.
- Follow the README's signed build and finalization process for an installable app. Compilation-only output does not establish working permissions or protected integrations.
- When delivering a change to the installed app, verify the intended bundle at `/Applications/Anchor.app`, its signature, matching built/installed executable hashes, and the active running copy. Preserve saved data and preferences during updates.
- Report compilation, automated checks, installed-app checks, and physical interaction checks accurately. Gestures, held global shortcuts, physical displays, and device transitions may need hands-on verification; identify that gap explicitly.
- For performance work, use `scripts/measure.sh Anchor <seconds> <label>` after at least five minutes of uptime. Compare equivalent configurations and workflows; distinguish RSS from physical footprint. Do not claim an improvement from an isolated or unsettled sample.

## Git workflow

- Inspect the current branch, worktree, and configured remotes before changing Git state. `origin` is the Anchor publication remote; the separate `atoll` remote is upstream reference material.
- Make focused commits at meaningful validated milestones and regularly push completed work to the configured Anchor remote, following repository protections and contribution rules.
- Inspect the staged diff before every commit. Include only intended changes; exclude secrets and generated artifacts unless intentionally tracked.
- Do not force-push, rewrite shared history, or bypass branch protection without explicit authorization.
- Verify successful pushes. In the final update, report meaningful commits, whether they reached GitHub, and any specific blocker or work that remains local.
