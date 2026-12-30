A question is a small panel beside the button that was pressed, with one sentence and two buttons.

- Ask only before something that nothing can bring back, or that a person has to know first. Whatever can be undone is done, and Undo stands over Record for some seconds.
- The title says what will happen: "Delete all 214 dictations?". The text says what is lost, in one or two sentences.
- The buttons say what they do: "Delete all" and "Cancel", never "Yes" and "No".
- When something is deleted, the keyboard is on Cancel. Otherwise it is on the button that goes on.
- It is not a window over the page. On Windows and Linux nothing else goes dark. On the Mac it is the system's own question.

```js
ask(button, { title, text, yes: "Delete all", isDanger: true, act: deleteAll })
```

## In code

| Where | Name | File |
| --- | --- | --- |
| Windows, Linux | `ask` | `apps/desktop/ui/window/controls.js` |
| Mac, the system's own | `confirmationDialog` | `apps/macos/OpenRamble/UI/Window/SettingsPrivacy.swift` |
