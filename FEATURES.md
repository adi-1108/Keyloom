# Keyloom features

[Usage and verification](README.md) covers the controls and the live checks. These notes explain the design choices.

## Preview and step through a macro

Use **Test target** to outline a control, click or drag path before acting. Preview checks focus, app ownership and permissions. An ambiguous or missing reference stops the search. Keyloom looks for images on demand and keeps screen captures in memory. **Step** runs one real instruction at a time. Closing the panel cancels pending steps.

Keyboard Maestro documents both [stepping through macros](https://wiki.keyboardmaestro.com/action/Debugger_Start) and [testing mouse positions and image targets](https://wiki.keyboardmaestro.com/action/Move_or_Click_Mouse). Keyloom reuses its existing image matcher and focus checks.

## Save a live view of the library

**Smart groups** combine scope, text, state, missing applications and actions. **Apps to fix** highlights enabled rules with missing targets. To group drag actions from multiple editors, choose the apps and select **Drag to cursor**. Relinking updates the matching app filters. Removing a group leaves the underlying rules intact.

Keyboard Maestro uses [Smart Groups in its editor](https://wiki.keyboardmaestro.com/manual/Editor_Window) with [search qualifiers](https://wiki.keyboardmaestro.com/manual/Search_Strings).

## Check device and permission problems in one place

**Diagnostics** and `keyloom doctor` use the same checks for permissions, conflicts, loaded revision, missing targets and devices. The report contains no rule text or clipboard content. Device notifications refresh the view. A keypad can appear as **Unknown** until it is claimed. The optional **Test mouse** checks assigned button presses with the outputs suppressed. Keyloom uses shared access to a separate USB mouse keypad. It verifies each device mapping after writing it and records its own changes for cleanup.

Choose a permission status to see the path of the running app. Keyloom rechecks on activation, on demand and briefly while setup is open. Accessibility and event posting are checked separately. The command line gets status from the running app over a local Mach message port. Live commands require an explicit opt-in in Settings each session.

[Karabiner's device conditions](https://karabiner-elements.pqrs.org/docs/json/complex-modifications-manipulator-definition/conditions/device/) distinguish input source from device presence. [Keyboard Maestro's USB trigger](https://wiki.keyboardmaestro.com/trigger/USB_Device) distinguishes attachment from removal.

## Give a thumb button separate tap and hold actions

A tap can open a palette. Holding the same button can activate a modifier layer for other keys on that mouse. Only buttons configured for both behaviors wait for the threshold. A second keypad button resolves the hold immediately. Changing apps, pausing or disconnecting cancels pending holds and releases outputs.

Karabiner documents separate [tap-alone](https://karabiner-elements.pqrs.org/docs/json/complex-modifications-manipulator-definition/to-if-alone/) and [held-key](https://karabiner-elements.pqrs.org/docs/json/complex-modifications-manipulator-definition/to-if-held-down/) behaviors.
