# PR 4: lock-down, tighten and strict hours

Actual iOS simulator UI (iPhone 17 Pro, iOS 26.5, Debug StillPhoneProtection). The tighten sheets are opened from "Home" fixture launches (the sheet is drawn and does nothing). Protection and strict hours come from a real launch, which is why strict hours is available and editable there.

- `before-tighten-menu-and-lockdown.png`: before. Tighten was a menu of menus, and the Lock-down screen was one long scroll.
- `after-tighten-sheet-active-dark-protection.png`: the tighten sheet (free, four choices, 1 h / 4 h / till 6 am), the sheet while tightened ("add more", "end early" behind the key), the sheet in dark mode, and the new "protection." screen.
- `after-strict-hours-calls-only.png`: the strict hours page and the Calls only preset sheet, then the editor after "use calls only". Nothing is saved until "turn on strict hours".
- `after-dark-protection-strict-and-old-lockdown.png`: protection and strict hours in dark mode, and the older Lock-down screen (now Protection › advanced) using the same strict hours editor.
- `after-review-ax5-sheet-protection-hint-strict-notes.png`: after the review fixes. The tighten sheet at the largest text size (the choices scroll; the actions stay pinned). Protection says why something can't change yet. The strict hours notes now say exactly what is free and what needs the key.
