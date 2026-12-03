Newer than asked: iOS 27 and macOS 27 Golden Gate are current: retuned Liquid Glass, a user slider "from ultraclear to fully tinted", edge-to-edge sidebars, iPhone Duo, touch-display Macs. https://www.apple.com/os/macos/ https://developer.apple.com/design/whats-new/

Keys: HIG/x = https://developer.apple.com/design/human-interface-guidelines/x; W25/n, W26/n = https://developer.apple.com/videos/play/wwdc2025/n/, .../wwdc2026/n/; ADA = https://developer.apple.com/design/awards/ (2026; add 2025/ or 2024/).

## 1. Design Awards
1. App winners (Delight, Inclusivity, Innovation, Interaction, Social Impact, Visuals): 2026 grug, Guitar Wiz, NBA, Moonlitt, Primary, Tide Guide; 2025 CapWords, Speechify, Play, Taobao, Watch Duty, Feather; 2024 Bears Gratitude, oko, Procreate Dreams, Crouton, Gentler Streak, Rooms. ADA ADA/2025/ ADA/2024/
2. Ship one idea: grug is "clever simplicity" with "no login, no cloud syncing, nothing extraneous". ADA
3. Adopt the system material: Moonlitt won for "best-in-class Liquid Glass integration, and easy onboarding". ADA
4. Tie the palette to the subject: Tide Guide's "palette is even designed to match the color of the sky". ADA
5. Accessibility wins outright: Guitar Wiz for VoiceOver, "Dynamic Type, Increased Contrast, and Differentiate Without Color". ADA

## 2. App icons
6. Supply a layered Icon Composer file, 1024x1024, unmasked; the system masks one rounded rectangle on iPhone, iPad and Mac. HIG/app-icons
7. Cover default, dark, clear (light, dark) and tinted (light, dark) with identical core features. HIG/app-icons
8. Use few filled, centred shapes on a plain or gradient background, without photos, screenshots or nonessential text. HIG/app-icons
9. "Avoid thin line weights and sharp corners"; add no highlights, shadows or glows yourself. HIG/app-icons

Unverified: grid and safe-area numbers.

## 3. Liquid Glass
10. Glass is for controls and navigation: "Don't use Liquid Glass in the content layer." HIG/materials
11. Never stack glass on glass or mix regular and clear variants. W25/219
12. Clear glass belongs only over rich media, with 35% dark dimming over bright content. HIG/materials
13. Tint one primary action by its background; other controls stay monochrome. HIG/color
14. Brand colour goes in the content layer, "where it scrolls beneath Liquid Glass controls". HIG/branding W26/251

## 4. Typography and layout
15. Minimum text is 11 pt on iOS, 10 pt on macOS (defaults 17, 13); avoid Ultralight, Thin and Light. HIG/typography
16. A custom font suits headlines with system body text, and must support Dynamic Type and Bold Text. HIG/branding
17. Layouts must hold at 200% text; macOS has no Dynamic Type. HIG/accessibility HIG/typography
18. Targets are 44x44 pt on iOS (minimum 28), 28x28 on macOS (minimum 20). HIG/accessibility
19. Respect safe areas, system margins and the Home Screen indicator; keep critical controls off a Mac window's bottom edge; give iPhone Duo compact and regular widths. HIG/layout HIG/going-full-screen HIG/designing-for-iphone-duo

Unverified: margin and line-length numbers.

## 5. Colour and accessibility
20. Contrast is at least 4.5:1 up to 17 pt, 3:1 for 18 pt or bold; aim for 7:1 with custom colours. HIG/accessibility HIG/dark-mode
21. Custom colours need light, dark and increased-contrast variants, and no in-app appearance switch. HIG/color HIG/dark-mode
22. State needs a shape, icon or label besides colour. HIG/accessibility
23. Under Reduce Motion use fades, tighter springs, no animated blur. HIG/accessibility
24. Custom controls need a label, a value and adjustable or custom actions. W26/220

## 6. macOS
25. A menu bar extra is a black-and-clear symbol in a 24 pt bar, opens a menu rather than a popover, and is removable. HIG/the-menu-bar
26. Toolbars have at most three groups, borderless symbols, one prominent trailing action and a title under 15 characters; no custom window frames. HIG/toolbars HIG/windows
27. Sidebars reach the window edge, show two levels at most, and icons follow the user's accent colour. W26/289 HIG/sidebars
28. Settings open with Command-Comma, with fixed toolbar panes and dimmed minimise and zoom buttons. HIG/settings

## 7. Symbols
29. Use standard SF Symbols for common actions, never in app icons or logos. HIG/icons HIG/sf-symbols
30. Custom icons share size, detail, stroke weight and perspective, with optical-centring padding. HIG/icons
31. Custom symbols need Ultralight-S, Regular-S and Black-S drawings with equal path and point counts, strokes converted to paths. https://developer.apple.com/documentation/uikit/creating-custom-symbol-images-for-your-app

## 8. Recording
32. The system draws an orange dot (a square under Differentiate Without Color) on iPhone and beside Control Center on Mac. https://support.apple.com/en-us/108331 https://support.apple.com/guide/mac-help/quickly-change-settings-mchl50f94f8f/mac
33. Voice Memos shows a live recording in the Dynamic Island. https://support.apple.com/guide/iphone/make-a-recording-iph4d2a39a3b/ios
34. Live Activity controls suit "apps that access the microphone to record live audio": one control, black island, ended when recording ends. HIG/live-activities

Unverified: Voice Memos' red circle and square shapes.

## Reference apps
- grug: one idea, hand-drawn down to the status bar.
- Moonlitt: single-purpose utility, exemplary Liquid Glass.
- Tide Guide: subject-driven palette, crisp charts.
- Guitar Wiz: music toolkit, complete accessibility.
- (Not Boring) Camera: loud tactile identity that works.
- iA Writer: distraction-free focus on words.
- Vocabulary: "quietly does everything right".
- Lumy: curated palette, elegant Live Activities.
- Speechify: voice app reducing cognitive load.
- oko: audio and haptic feedback, flawless VoiceOver.
