# Icon family and app icon: craft rules and platform requirements

Research date: 3 December 2026. Web sources only.

How to read this file:

- Every claim carries a link to the page it came from.
- **Unverified** means I could not confirm it against a page I fetched (it comes from memory or from a third party measuring someone else's file).
- **Derived** means I worked it out from the rules in the linked sources. It is my arithmetic, not a published rule.
- Statements are paraphrased, not quoted.

Subject: a family of solid, filled icons built from a kit of blocks (circle, square, triangle, half-disc, slab, column), plus an app icon, for iPhone (iOS 26), Mac (macOS 26), Windows 11 and Linux (GNOME). iOS 27 and macOS 27 already exist and change how Liquid Glass icons render; where a source covers that, it is noted.

---

## 1. Icon family craft

### 1.1 What the main systems use

| System | Canvas | Padding and live area | Keyline shapes | Stroke | Corner radius | Source |
| --- | --- | --- | --- | --- | --- | --- |
| Material | 24 x 24 dp, drawn at 100% | 2 dp padding, 20 x 20 live area. Content may reach into the padding when it needs more weight, never past the trim | Circle 20. Square 18. Portrait rectangle 16 x 20. Landscape rectangle 20 x 16 | 2 dp (down to 1.5 dp for complex icons) | 2 dp outside. Inside corners square. Shapes 2 dp wide or less are not rounded. Allowed range 0 to 4 dp | [M3 designing icons](https://m3.material.io/styles/icons/designing-icons), [M2 system icons](https://m2.material.io/design/iconography/system-icons.html) |
| Material, other sizes | 20, 40, 48 dp. The 20 dp size is for dense desktop layouts | 20 dp icon: 16 x 16 live area, 2 dp padding | not given per size | | | same pages |
| IBM (Carbon) | 32 x 32 px master | 2 px padding, 28 px live | Key shapes: circle, square, portrait and landscape rectangle | 2 px | 2 px, larger radii in steps of 2 | [IBM UI icons design](https://www.ibm.com/design/language/iconography/ui-icons/design/) |
| IBM, scaled sizes | 24 / 20 / 16 px | padding 1.5 / 1.25 / 1 px, live 21 / 17.5 / 14 px | | 1.5 / 1.25 / 1 px | 1.5 / 1.25 / 1 px | same page, [Carbon icon usage](https://carbondesignsystem.com/elements/icons/usage/) |
| Phosphor (current, 16 unit grid) | 16 units | | Square 11 x 11. Circle 12 | regular 1, thin 0.5, light 0.75, bold 1.5 | 0.5 | [Phosphor issue 514](https://github.com/phosphor-icons/homepage/issues/514) |
| Phosphor (older Android rules) | 48 x 48 | 6 px trim | Circle 28. Square 25. Landscape 28 x 22. Portrait 22 x 28 | 1.5 px centred | | [Icon grids and keylines demystified](https://minoraxis.medium.com/icon-grids-keylines-demystified-5a228fe08cfd) |
| Lucide | 24 x 24 | 1 px safe zone | | 2 px | 2 px on shapes at least 8 px, 1 px on smaller ones | [Lucide icon design guide](https://lucide.dev/guide/design/icon-design-guide) |
| Streamline | Core set on a 14 x 14 grid, Micro set on a 10 x 10 grid | frame, safe area, primary and secondary grid | circles slightly larger than squares; rectangles take the circle's long side and are narrower than the square | | | [Grids and keyshapes](https://blog.streamlinehq.com/grids-and-keyshapes/), [Micro icons](https://blog.streamlinehq.com/micro-icons/) |
| GNOME symbolic | 16 x 16 px, the margin is inside the 16 | | | 2 px for main features, 1 px avoided | | [GNOME UI icons](https://developer.gnome.org/hig/guidelines/ui-icons.html) |
| Heroicons | 24, 20 and 16 px, each drawn on its own | | | | | [Heroicons Micro](https://tailwindcss.com/blog/heroicons-micro) |
| Fluent 2 | Regular and Filled themes | | | | | [Fluent 2 iconography](https://fluent2.microsoft.design/iconography) |

Apple gives no fixed grid for custom interface icons. It asks for the same size, level of detail, stroke weight and perspective across a set, for sizes adjusted by visual weight, and for extra padding where an icon needs optical centring. [Apple HIG, Icons](https://developer.apple.com/design/human-interface-guidelines/icons)

**Unverified:** the Fluent System Icons drawn sizes (16, 20, 24, 28, 32, 48) are from memory. The Fluent 2 page I fetched does not list them.

### 1.2 Visual weight: circle, square, triangle

The published numbers disagree, because they answer slightly different questions. Treat them as a range and settle it by eye.

- Equal area: a circle has the same area as a square when its diameter is 112.84% of the square's side. For shapes with holes or points, compare the area of the convex hull. [Bjango, optical adjustments](https://bjango.com/articles/opticaladjustments/)
- Material's keylines follow this closely: circle 20 gives about 314 square units, square 18 gives 324. [Logical versus optical](https://blog.damato.design/posts/logical-optical/)
- Type design uses much smaller corrections: a circle looks as large as a square when its diameter is 3% greater; a triangle when it is 3% taller and 5% wider; a square looks square when it is 1% taller than wide. [Karow, via Type Culture](https://typeculture.com/wp-content/uploads/2016/02/tc_article_6.pdf)
- A common interface figure sits between: a 120 px square next to a 126 px circle (5%). [Marvel, optical adjustment](https://marvelapp.com/blog/optical-adjustment-logic-vs-designers/)
- Overshoot (round or pointed shapes going slightly past the line that flat shapes stop at) is usually 1 to 3% of the height. These are craft conventions, not measured constants. [Optical versus mathematical](https://www.mocmallen.com/blog/optical-versus-mathematical)
- Compact shapes need less of the artboard; pointed shapes and shapes with small details need more. If an icon looks better with a part sticking out of the grid, let it stick out. [Shestopalov, balanced interface icons](https://medium.com/design-bridges/icon-set-3b4fc87dc6b5)
- A solid fill carries more weight than an outline of the same size, so a filled round shape needs less enlarging than an outlined one. [Shestopalov, optical effects](https://medium.com/design-bridges/optical-effects-9fca82b4cd9a)

Centring:

- Centre a triangle by its centroid, not by its bounding box. [Bjango](https://bjango.com/articles/opticaladjustments/)
- For a triangle pointing right with depth w, that means moving it toward its point by w/6 (4 px for a triangle 24 px deep). [Optical versus mathematical](https://www.mocmallen.com/blog/optical-versus-mathematical)
- **Derived:** a half-disc of radius r has its centroid 0.424 r from the flat edge, while the box centre is 0.5 r from it. To centre it by weight, move it toward the curved side by 0.076 r (about 1 px for a half-disc 20 px wide).

A real, checkable example. These are the coordinates in Google's own 24 px filled glyphs ([source files](https://github.com/google/material-design-icons/tree/master/src)):

| Glyph | Shape on the 24 grid | Note |
| --- | --- | --- |
| Record (`fiber_manual_record`) | circle, diameter 16 | 80% of the live area |
| Stop | square 12 x 12, from 6 to 18 | 60% of the live area; side is 75% of the record circle |
| Pause | two bars 4 wide and 14 tall, 4 apart | gap equals bar width |
| Play (`play_arrow`) | triangle 11 deep, 14 tall, x from 8 to 19 | box is 1.5 px right of centre, which puts the centroid at x 11.67, almost on centre |
| Warning | triangle 22 wide, 19 tall, x from 1 to 23, y from 2 to 21 | reaches 1 px into the padding on both sides; mark inside is 2 px wide |

Two things follow. Media glyphs sit well inside the keyline shapes, and a triangle is allowed to break the live area to hold its weight.

### 1.3 Keylines for this kit

**Derived** from the rules above (Material keylines, IBM padding at 16 and 32, Material's 20 dp live area, equal-area square at about 0.89 of the circle, even whole pixels so that centres fall on pixel edges). Check each row with the blur test before adopting it.

| Size | Padding | Live area | Circle | Square | Column (w x h) | Slab (w x h) | Half-disc (w x h) | Triangle pointing right (depth x height, x range) |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 16 | 1 | 14 | 14 | 12 | 10 x 14 | 14 x 10 | 14 x 7 | 10 x 12, x 5 to 15 |
| 20 | 2 | 16 | 16 | 14 | 12 x 16 | 16 x 12 | 16 x 8 | 12 x 14, x 6 to 18 |
| 24 | 2 | 20 | 20 | 18 | 16 x 20 | 20 x 16 | 20 x 10 | 14 x 16, x 7 to 21 |
| 32 | 2 | 28 | 28 | 24 or 26 | 22 x 28 | 28 x 22 | 28 x 14 | 21 x 24, x 9 to 30 |

Notes on the table:

- The triangle rows are close to equilateral (depth is 0.866 of height) and are placed so the centroid is within a third of a pixel of the canvas centre.
- An upward triangle for a warning cannot be centred by centroid inside the live area. Do what Material does: make it wider than the live area (22 of 24) and sit it on the lower keyline.
- These are the largest extents. A glyph such as stop or record may sit smaller, as in the Material example.

### 1.4 Corner radius

- Material: 2 dp on outside corners at 24 dp, inside corners square, no rounding on parts 2 dp wide or less. [M3](https://m3.material.io/styles/icons/designing-icons)
- IBM: 2 px at 32, 1.5 at 24, 1.25 at 20, 1 at 16. [IBM](https://www.ibm.com/design/language/iconography/ui-icons/design/)
- Lucide: 2 px on shapes at least 8 px across, 1 px on smaller ones. [Lucide](https://lucide.dev/guide/design/icon-design-guide)
- Windows app icons: 2 px outside radius at 48 px, 1 px inside. [Windows app icon design](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-design)
- **Derived** for whole pixels: radius 1 px at 16 and 20, 2 px at 24 and 32, or 0 everywhere if the kit is meant to be sharp. One rule for the whole family.

### 1.5 Gaps and counters

- Keep at least 2 px between separate elements and inside shapes on a 24 px canvas. The test: a 2 px circle must fit in every gap. [Lucide](https://lucide.dev/guide/design/icon-design-guide)
- Pick one smallest gap and use it across the set. For line icons the gap equals the stroke width. Shapes are either clearly apart or properly joined, never almost touching. [Shestopalov](https://medium.com/design-bridges/icon-set-3b4fc87dc6b5)
- Too little space between parts makes an icon read as one blob at small sizes. [Phosphor, 7 principles](https://uxdesign.cc/7-principles-of-icon-design-e7187539e4a2)
- Scaling a 24 px drawing to 16 px collapses strokes and gaps, which is why small sizes are redrawn. [Streamline, Micro icons](https://blog.streamlinehq.com/micro-icons/)
- At 16 px GNOME uses 2 px for main features and avoids 1 px. [GNOME UI icons](https://developer.gnome.org/hig/guidelines/ui-icons.html)
- Material's pause glyph is a clean reference: bars 4 px, gap 4 px. [source files](https://github.com/google/material-design-icons/tree/master/src/av/pause)
- **Derived:** 2 px gaps and counters at 24 and 32; at 16 never less than 1 whole pixel, and 2 px where the gap is the thing that separates two blocks.

### 1.6 Pixel snapping

- Put icons on whole pixel positions. [M3](https://m3.material.io/styles/icons/designing-icons)
- Snap every shape to the pixel grid, use whole pixel sizes, expand strokes to fills. [IBM](https://www.ibm.com/design/language/iconography/ui-icons/design/)
- Align arc centres and the ends of diagonals to the grid too. [Lucide](https://lucide.dev/guide/design/icon-design-guide)
- Diagonals at 45, 30 and 60 degrees render sharper than odd angles. [Shestopalov](https://medium.com/design-bridges/icon-set-3b4fc87dc6b5) IBM works in 45 degree angles with 15 degree steps. [IBM](https://www.ibm.com/design/language/iconography/ui-icons/design/)
- After an optical correction, round to the nearest whole pixel. [Bjango](https://bjango.com/articles/opticaladjustments/)
- No stray values such as 8.999 px; clean anchors, as few as the shape needs. [Shestopalov](https://medium.com/design-bridges/icon-set-3b4fc87dc6b5)

### 1.7 How many sizes to draw

- IBM ships four: 16, 20, 24, 32. [IBM](https://www.ibm.com/design/language/iconography/ui-icons/design/)
- Heroicons draws 24, 20 and 16 separately and redrew the 16 px set from scratch, dropping detail icon by icon, because icons come out sharper when made for the exact size. [Heroicons Micro](https://tailwindcss.com/blog/heroicons-micro)
- GitHub drew a separate 16 px set tuned pixel by pixel. [The making of Octicons](https://github.blog/news-insights/the-making-of-octicons/)
- GNOME draws at 16 and allows 32, 64 and 128 by scaling; other sizes are discouraged. [GNOME UI icons](https://developer.gnome.org/hig/guidelines/ui-icons.html)
- Windows needs 16, 20, 24 and 32 px for the notification area at 100, 125, 150 and 200% scaling. [Windows app icon construction](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-construction)
- Conclusion: draw 16, 20, 24 and 32 as four separate drawings. A kit of solid blocks makes this cheap, since each block only changes its whole-pixel size.

### 1.8 Filled or outlined

- Fluent: Regular for wayfinding, Filled for selected states and for small places that need more weight and readability. Status modifiers are always filled and sit bottom right. 12 px icons are informational only. [Fluent 2](https://fluent2.microsoft.design/iconography)
- Apple: outline suits toolbars and lists next to text; fill gives more emphasis and suits tab bars, swipe actions and selection. Enclosed shapes help at small sizes. [Apple HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- Material: one FILL axis from 0 to 1, meant for state changes. [Material Symbols guide](https://developers.google.com/fonts/docs/material_symbols)
- Streamline finds its solid micro set the most legible at very small sizes. [Micro icons](https://blog.streamlinehq.com/micro-icons/)
- Research: a study with 1,260 people found neither style better overall; outlined white on black was about 170 ms slower; the shape itself mattered more than the style; the microphone showed no difference. [Viget summary](https://www.viget.com/articles/are-hollow-icons-really-harder-to-recognize-a-research-study), [paper](https://doi.org/10.17615/jqx8-3d26)
- A 2025 study found solid icons recognised and found faster, most of all when unfamiliar; the gap shrinks as people learn the icons. [paper](https://doi.org/10.1002/hfm.70006)
- Mixing filled and outlined in one set makes people read a difference in importance or state, so do it only on purpose. [Shestopalov](https://medium.com/design-bridges/icon-set-3b4fc87dc6b5)
- Conclusion: filled as the one default is well supported, most of all for small sizes and unfamiliar signs.

### 1.9 Testing recognisability

- Blur or squint: every icon should turn into a blob of about the same size and density. [Shestopalov](https://medium.com/design-bridges/optical-effects-9fca82b4cd9a), [Phosphor](https://uxdesign.cc/7-principles-of-icon-design-e7187539e4a2), [Lucide](https://lucide.dev/guide/design/icon-design-guide)
- Test sheets: put each icon next to its siblings at several sizes and colours. [Phosphor](https://uxdesign.cc/7-principles-of-icon-design-e7187539e4a2)
- Five second rule: if it takes longer than five seconds to think of an icon for something, the icon alone is unlikely to work. [NN/g, icon usability](https://www.nngroup.com/articles/icon-usability/)
- Recognition test: show the icon with no label and no context and ask what it is (about five people). Information scent test: show it with little context and ask what it would do. Memorability: ask again after a couple of weeks. [NN/g, icon testing](https://www.nngroup.com/articles/icon-testing/), [NN/g, how to test digital icons](https://www.nngroup.com/articles/how-to-test-digital-icons/)
- Four things to score: findability, recognition, information scent, attractiveness. [NN/g](https://www.nngroup.com/articles/icon-testing/)
- Pair icons with a visible text label wherever space allows. [NN/g](https://www.nngroup.com/articles/icon-usability/)
- GNOME: a figure made of negative space must still read when the colours are inverted, and a stop square reads as stop only next to other media signs. Its Symbolic Preview tool shows icons in context. [GNOME UI icons](https://developer.gnome.org/hig/guidelines/ui-icons.html)
- IBM: icons are one colour and must pass 4.5:1 contrast. [IBM usage](https://www.ibm.com/design/language/iconography/ui-icons/usage/)

---

## 2. Custom symbols on Apple platforms

### 2.1 Template, weights, scales

- Start in the SF Symbols app: duplicate a system symbol as a custom symbol, or export a template (File, Export Template). [Creating custom SF Symbols](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols)
- Static template: 27 drawings (9 weights times 3 scales) plus one margin set. Variable template: 3 sources, `Ultralight-S`, `Regular-S`, `Black-S`; the system interpolates the other 24. [same page](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols)
- Interpolation works only if the three sources are paths with the same number of paths and control points in the same order. [same page](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols)
- Scale factors against medium: small 0.783, medium 1.0, large 1.29. [same page](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols)
- Rules for the drawing: strokes converted to paths, flat fills only, closed shapes, no hidden paths, SVG exported with at least 7 decimal places, the `template-version` note kept, then File, Validate Templates. [same page](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols)
- For a kit of solid blocks the three-source variable template fits well: each block keeps the same points and only grows.

### 2.2 Alignment with text

- The template has a Guides layer with baseline and cap height lines and a reference letter A. Scales are defined against cap height. [Creating custom SF Symbols](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols), [HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- Side margins are set with guides such as `left-margin-Regular-S`. Negative margins are allowed and are the right tool for badges that hang outside the body. [same pages](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols)
- Match the weight of the symbol to the text next to it. [HIG, Icons](https://developer.apple.com/design/human-interface-guidelines/icons)

### 2.3 Rendering modes

- Four modes: monochrome, hierarchical, palette, multicolour. Gradients arrived with SF Symbols 7. [HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- A custom symbol is annotated in layers per mode, stored as classes such as `monochrome-0`, `hierarchical-0:primary`, `multicolor-1:systemBlueColor`. The hierarchical layers are reused for palette. [Annotating custom SF Symbols](https://developer.apple.com/documentation/technologyoverviews/annotating-custom-sf-symbols)
- Export with File, Export Symbol so the annotations stay. Reordering or removing paths afterwards breaks them. [same page](https://developer.apple.com/documentation/technologyoverviews/annotating-custom-sf-symbols)

### 2.4 Variable colour and variable draw

- Variable colour lights layers at thresholds. With four layers: above 0%, from 26%, from 51%, from 76%. [Annotating custom SF Symbols](https://developer.apple.com/documentation/technologyoverviews/annotating-custom-sf-symbols)
- Use it to show a value that changes (level, strength, progress), not to add depth. [HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- Variable draw draws a path to a given fraction. One symbol cannot do variable colour and variable draw at once. [Annotating custom SF Symbols](https://developer.apple.com/documentation/technologyoverviews/annotating-custom-sf-symbols)

### 2.5 Symbol effects

- The set: Appear, Disappear, Bounce, Scale, Pulse, Variable Color, Replace (down-up, up-up, off-up), Magic Replace, Wiggle, Breathe, Rotate, Draw On, Draw Off. [HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- Apple's own example for Breathe is a recording that is under way. [same page](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- Magic Replace is the default replace and handles slashes and badges best. [same page](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- Draw, Variable Draw and Magic Replace work with custom symbols. [SF Symbols](https://developer.apple.com/sf-symbols/)
- For the effects to work, draw whole shapes and cut them with erase layers instead of drawing pre-cut pieces. Mark layers Can Rotate or Can Pulse, and add guide points for Draw On and Off. [Annotating custom SF Symbols](https://developer.apple.com/documentation/technologyoverviews/annotating-custom-sf-symbols), [HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- Do not draw enclosures and badges by hand; use the component library in the app. [HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)

### 2.6 When to use system symbols

- Apple added a table of standard icons on 9 June 2025 and asks apps to use the same icons as the system for common actions. [HIG, Icons](https://developer.apple.com/design/human-interface-guidelines/icons), [HIG, the menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar)
- From that table: Share `square.and.arrow.up`, Copy `document.on.document`, Paste `document.on.clipboard`, Delete `trash`, Search `magnifyingglass`, More `ellipsis`, Done `checkmark`, Cancel `xmark`, Add `plus`, Compose `square.and.pencil`, Rename `pencil`, Undo `arrow.uturn.backward`, Filter `line.3.horizontal.decrease`, Account `person.crop.circle`. [HIG, Icons](https://developer.apple.com/design/human-interface-guidelines/icons)
- **Unverified:** Settings is not in that table. The usual symbol, `gearshape`, is from memory.
- Licence: SF Symbols, and images that could be confused with them, may not be used in app icons, logos or trademarks. [HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols)
- Conclusion: on Apple platforms the custom family should cover the product's own signs (its states and its own actions) and leave share, copy, delete, search and more to the system symbols.

---

## 3. App icons in 2026

### 3.1 iOS 26 and macOS 26: canvas and layers

- One layout for iPhone, iPad and Mac: 1024 x 1024 px, square, unmasked. The system applies the rounded rectangle. Watch uses 1088 x 1088. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- An icon is a background layer plus one or more foreground layers. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- Icon Composer: export each layer as SVG at full canvas size (PNG only for raster art or mesh gradients), text as outlines, layers numbered back to front, no mask, no blurs, no shadows, no background baked in. [Creating your app icon using Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
- At most four groups. Glass is set per group: mode (individual or combined), specular (off, automatic, inside, outside), blur, refraction, translucency, shadow. Each layer can switch glass off. [same page](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
- Position and scale can differ per platform inside the one file. [same page](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
- Adding the `.icon` file replaces the asset catalog icon. Older systems get flat icons generated at build time. [same page](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
- Icon Composer needs macOS Tahoe 26.4 or later and can export flattened images for marketing. [Icon Composer](https://developer.apple.com/icon-composer/)
- Colour spaces: sRGB, Gray Gamma 2.2, Display P3. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- If only a bitmap is supplied, the system splits it into two layers by itself and gives glass only to large simple shapes. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- Without Icon Composer: iOS can generate everything from one 1024 px image; macOS needs an asset for each size. [Configuring your app icon](https://developer.apple.com/documentation/xcode/configuring-your-app-icon)
- Before OS 27, specular inside and outside both simply read as on, and refraction has no visible effect. [Creating your app icon using Icon Composer](https://developer.apple.com/documentation/xcode/creating-your-app-icon-using-icon-composer)
- iOS 27 lowers translucency so icons look sharper; existing files adapt without changes. Clear mode glass ignores the iOS 27 transparency slider. [WWDC26 Icon Composer lab](https://developer.apple.com/videos/play/wwdc2026/8012/)

### 3.2 Appearances and how the monochrome ones are made

- Six appearances: default, dark, clear light, clear dark, tinted light, tinted dark. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- You annotate three: Default, Dark and Mono. The six come from those. [WWDC25, Create icons with Icon Composer](https://developer.apple.com/videos/play/wwdc2025/361/)
- One Mono annotation in greys feeds clear light, clear dark and every tinted mode. [WWDC26 lab](https://developer.apple.com/videos/play/wwdc2026/8012/)
- For Mono, set the most recognisable element to white and map the rest to greys. There is an automatic conversion, but tune it by hand. [WWDC25 361](https://developer.apple.com/videos/play/wwdc2025/361/)
- Use the widest range in Mono: at least one foreground element near white, darks really dark. [WWDC26 lab](https://developer.apple.com/videos/play/wwdc2026/8012/)
- The icon must be recognisable with no colour at all, both for clear and tinted modes and for colour-blind people. [WWDC26 lab](https://developer.apple.com/videos/play/wwdc2026/8012/)
- Keep the same core features in every appearance. Alternate icons need their own dark, clear and tinted versions. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- Use the system light and system dark background presets, not pure white and pure black. Coloured backgrounds are encouraged. [WWDC25, Say hello to the new look of app icons](https://developer.apple.com/videos/play/wwdc2025/220/)
- In an asset catalog (no Icon Composer), tinted is supplied as a greyscale image and dark with a transparent background. [Configuring your app icon](https://developer.apple.com/documentation/xcode/configuring-your-app-icon)

### 3.3 Safe areas and marks that hold up

- Keep the main content centred; the mask and the glass edge eat the borders. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- The Watch canvas is larger, so elements that touch the edge need scaling there. [WWDC25 361](https://developer.apple.com/videos/play/wwdc2025/361/)
- Apple's templates are on the [design resources page](https://developer.apple.com/design/resources/).
- **Unverified** (a third party measuring Apple's Figma template for OS 27): the grid has 8 divisions of 128 px, guide circles of 820, 512 and 204 px, a corner radius of about 22.37% with 60% smoothing, and four layer slots. [third-party spec](https://github.com/seunghan91/ios27-design-system/blob/main/docs/icon-spec.md)
- What holds up, in Apple's words paraphrased: filled, overlapping shapes; as few shapes as possible; a simple background; clear edges; a frontal, flat view. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons), [WWDC25 220](https://developer.apple.com/videos/play/wwdc2025/220/)
- What fails: thin lines, sharp corners, soft or feathered edges, baked highlights, shadows, bevels, blurs and glows, text that is not essential. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- Narrow shapes look puffy once the specular highlight is on; switch specular off for them. [WWDC25 361](https://developer.apple.com/videos/play/wwdc2025/361/)
- Simple geometry, not fine detail. [WWDC26 lab](https://developer.apple.com/videos/play/wwdc2026/8012/)
- Note for this kit: Apple's advice against sharp corners applies to the triangle. In the app icon its points need a radius.

### 3.4 macOS 26 shape rules

- On macOS 26 the rounded rectangle is a mask, as on iPhone. Icons with their own outline are scaled down and placed inside it. [WWDC25 220](https://developer.apple.com/videos/play/wwdc2025/220/)
- Irregular icons get a background supplied by the system. [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
- In practice that background is a grey box and the icon inside it is about 20% smaller. [9to5Mac, icon changes](https://9to5mac.com/2025/08/07/macos-26-icon-changes/), [9to5Mac, grey box](https://9to5mac.com/2025/08/08/macos-tahoe-fix-gray-box-icons/), [heise](https://www.heise.de/en/news/Icons-in-macOS-26-Fighting-the-Squircle-Prison-11075561.html)
- Designer advice: treat the rounded rectangle as the canvas to compose on, not as a frame around an older icon. The corner shape itself changed from the Big Sur one. [The shape of apps](https://parakeet.co/blog/the-shape-of-apps/)
- Workarounds for odd shapes exist but go against the system. [How to bring back oddly shaped icons](https://simonbs.dev/posts/how-to-bring-back-oddly-shaped-app-icons-on-macos-26-tahoe/)

### 3.5 Windows 11: app icon

- Sizes Windows asks for, by place and display scaling (100, 125, 150, 200, 250, 300, 400%). [Windows app icon construction](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-construction)

| Place | Sizes in px |
| --- | --- |
| Context menu, title bar, notification area | 16, 20, 24, 32, 40, 48, 64 |
| Taskbar, search, all apps list | 24, 30, 36, 48, 60, 72, 96 |
| Start pins | 32, 40, 48, 64, 80, 96, 256 |

- The stated bare minimum is 16, 24, 32, 48 and 256. Windows takes an exact match first, otherwise the next size up and scales it down. [same page](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-construction)
- Packaged apps (MSIX): `AppList.targetsize` at 16, 20, 24, 30, 32, 36, 40, 48, 60, 64, 72, 80, 96, 256, in three sets: default (plated), `_altform-unplated` (dark theme) and `_altform-lightunplated` (light theme). If the unplated sets are missing, Windows puts the icon on a system backplate. [same page](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-construction)
- Also for packaged apps: `Square44x44Logo` and `Square150x150Logo` at 100, 200 and 400% as a minimum, and `StoreLogo` on a 50 px base. Windows 11 no longer shows tiles, but the Store still needs the medium tile at 100%. A transparent background is preferred. [same page](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-construction)
- **Unverified:** the exact list of frames Microsoft recommends inside a Win32 `.ico`. The table on that page is an image and did not come through. The older guide lists 16, 32, 48, 256, with only the 256 frame PNG compressed. [Windows 7 era icon guide](https://learn.microsoft.com/en-us/windows/win32/uxguide/vis-icons)
- A build tool's own requirement, for comparison: Tauri wants an `.ico` with 16, 24, 32, 48, 64 and 256, with the 32 px frame first. [Tauri, app icons](https://v2.tauri.app/develop/icons/)
- Design rules: 48 x 48 grid; outside corner radius 2 px at 48, inside 1 px; no more than two metaphors; no lettering; straight-on view; at least half of the icon passes 3.0:1 against both light and dark themes; do not depend on colour alone. Windows 11 no longer needs separate high contrast app icon assets. [Windows app icon design](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-design)
- Product icons should be simplified below 48 px and made for specific sizes, not scaled. [Fluent 2](https://fluent2.microsoft.design/iconography)

### 3.6 Windows 11: notification area (tray) icon

- Sizes: 16, 20, 24 and 32 px cover 100, 125, 150 and 200%; 40, 48 and 64 cover 250, 300 and 400%. [Windows app icon construction](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-construction)
- The older guide asks for 16, 20 and 24 px versions. [Notification area guide](https://learn.microsoft.com/en-us/windows/win32/uxguide/winenv-notification)
- From the same guide: prefer a unique outline and a symbol over a realistic picture; show status with one overlay at the bottom right; avoid large areas of pure red, yellow or green in the base icon, because those colours are kept for status; no flashing, no long animations, no frequent status changes. [same page](https://learn.microsoft.com/en-us/windows/win32/uxguide/winenv-notification)
- Light and dark taskbar: the taskbar follows the system setting `SystemUsesLightTheme`, which is separate from the app setting `AppsUseLightTheme`. Apps ship a light glyph for the dark taskbar and a dark glyph for the light one and swap when the setting changes. [Electron issue 24335](https://github.com/electron/electron/issues/24335), [example pull request](https://github.com/Agent-Field/agentfield/pull/791), [Windows themes](https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/ui/apply-windows-themes)
- This two-glyph rule is established practice. I found no Microsoft page that states it as a rule for tray icons.

### 3.7 Linux and GNOME

- GNOME app icon: full colour, drawn in a 128 x 128 px area without filling it, judged at 64 px, also shown at 32 px. 2 px grid. Simple and geometric but not flat: a front face up to 2 units (4 px) tall, shaded darker. No shadow outside the outline. Icons share a baseline. Each app's icon is unique. [GNOME app icons](https://developer.gnome.org/hig/guidelines/app-icons.html)
- Every app also ships a symbolic icon with the same metaphor. It is used in the shell and in High Contrast. [GNOME app icons](https://developer.gnome.org/hig/guidelines/app-icons.html), [themed icons](https://developer.gnome.org/documentation/tutorials/themed-icons.html)
- Install paths: `hicolor/scalable/apps/APPID.svg` (or `hicolor/256x256/apps/APPID.png`) and `hicolor/symbolic/apps/APPID-symbolic.svg`. [GNOME integration guide](https://developer.gnome.org/documentation/guidelines/maintainer/integrating.html)
- Only icons loaded by name through the icon theme are recoloured. [themed icons](https://developer.gnome.org/documentation/tutorials/themed-icons.html)
- Flatpak: the icon is named after the app ID, PNG or SVG, square, at most 512 x 512, under `/app/share/icons/hicolor/$size/apps/`. [Flatpak conventions](https://docs.flatpak.org/en/latest/conventions.html)
- Flathub quality rules: SVG or PNG of at least 256 x 256; do not fill the canvas or touch the edges; good contrast on light and dark; no baked shadow; not too detailed, and a flat one-colour symbol is too simple. Brand colours for light and dark are part of the listing. [Flathub quality guidelines](https://docs.flathub.org/docs/for-app-authors/metainfo-guidelines/quality-guidelines)
- The base rules (hicolor as fallback theme, PNG and SVG, size and scale directories) are in the [icon theme specification](https://specifications.freedesktop.org/icon-theme-spec/latest/).
- **Unverified:** the full list of hicolor size directories (commonly 16, 22, 24, 32, 48, 64, 128, 256, 512 and scalable). Both mirrors of the theme index refused automated reads.
- A build tool's own expectation: PNGs at 32, 128, 256 (as 128 at 2x) and 512. [Tauri, app icons](https://v2.tauri.app/develop/icons/)
- Tray: GNOME has shown no status icons by default since 3.26 and points people to an extension. [GNOME blog, status icons](https://blogs.gnome.org/aday/2017/08/31/status-icons-and-gnome/), [AppIndicator extension](https://extensions.gnome.org/extension/615/appindicator-support/), [OMG Ubuntu](https://www.omgubuntu.co.uk/2024/08/gnome-official-status-icons-extension)
- The StatusNotifierItem specification leaves the look to the host. [SNI spec](https://specifications.freedesktop.org/status-notifier-item/latest/)
- KDE's guidance: a one-colour dark icon, colour only to signal state; pass an icon name, not a bitmap. [KDE HIG 2021 copy](https://aresluna.org/ui-style-guides/KDE/KDE%20Human%20Interface%20Guidelines%20(2021)/platform/tray/index.html), [KStatusNotifierItem](https://api.kde.org/kstatusnotifieritem.html)
- Old style tray icons were 22 x 22 px. [KDE developer blog](https://blog.martin-graesslin.com/blog/2014/03/system-tray-in-plasma-next/)

---

## 4. Menu bar extras on macOS

- Apple suggests a symbol, drawn in black and clear only. The system colours it so it works on light and dark bars and when selected. [HIG, the menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar#Menu-bar-extras)
- The menu bar is 24 pt high. [same page](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar#Menu-bar-extras)
- A template image holds only black and clear; alpha may vary. [NSImage isTemplate](https://developer.apple.com/documentation/appkit/nsimage/istemplate)
- Show a menu, not a popover; let people choose whether the extra is shown; do not depend on it being visible; offer the same commands elsewhere. [HIG, the menu bar](https://developer.apple.com/design/human-interface-guidelines/the-menu-bar#Menu-bar-extras)
- Entry points: [MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra), [NSStatusItem](https://developer.apple.com/documentation/appkit/nsstatusitem).
- Sizes in practice: the bar has been 24 pt since Big Sur and is taller on notched MacBook Pros, but the working area stays 22 pt. A round item drawn 16 x 16 pt matches the weight of the system's own items. No padding unless needed for centring. [Bjango, designing menu bar extras](https://bjango.com/articles/designingmenubarextras/)
- Formats: one SVG, one PDF, or a PNG pair at 1x and 2x. So 16 x 16 pt is 16 and 32 px, and the 22 pt maximum height is 22 and 44 px. [Bjango](https://bjango.com/articles/designingmenubarextras/)
- State through opacity: Apple shows disabled items at about 35%. Check with Reduce Transparency on. [Bjango](https://bjango.com/articles/designingmenubarextras/)
- Full colour is technically possible, but template is preferred. [Bjango](https://bjango.com/articles/designingmenubarextras/)

What Apple itself does with colour in the menu bar:

- The system shows small coloured dots next to Control Center: orange for microphone, green for camera, purple for system audio. [Apple, Control Center on Mac](https://support.apple.com/guide/mac-help/quickly-change-settings-mchl50f94f8f/mac), [Apple, what's in the menu bar](https://support.apple.com/guide/mac-help/whats-in-the-menu-bar-mchlp1446/mac)
- A screen recording is stopped with a stop button that appears in the menu bar. [Apple, screenshots and recordings](https://support.apple.com/guide/mac-help/take-a-screenshot-mh26782/mac)
- So the system already tells the person the microphone is live. An app's own extra only has to say what the app is doing.

How apps show a recording state (documentation of smaller Mac apps; I found no such page for the best-known ones):

- Icon turns red and shows elapsed time: [example 1](https://ravisd.io/help/menu-bar-and-shortcut), [example 2](https://toads.io/docs/record/recording/), [example 3](https://framecast.pro/blog/how-to-stop-screen-recording-on-mac/)
- Shape change, no colour: the centre circle becomes larger and filled while recording, with optional duration text: [example](https://talat.app/docs/recordings/recording-status)
- Elapsed timer beside the icon: [example](https://docs.meetjamie.ai/getting-started/menu-bar)
- Four looks: the mark; a red dot with a timer; three dots while transcribing; an arrow when an update waits: [example](https://wrapscribe.com/docs/features)
- Record circle becomes a stop square: [example](https://tapscribe.app/docs/record-a-meeting/)

Conclusion: a change of shape keeps the image a template, works on any bar colour and for people who do not see red. Red with a timer is the common habit, but it needs a non-template image and must not be the only signal.

---

## 5. What makes an app icon distinctive

From Apple:

- One idea, shown in a simple and unique way with as few shapes as possible. No copies of interface elements, no photos. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)
- Reduce the idea to its essence, and keep asking how much can be removed before the meaning goes. [WWDC26 lab](https://developer.apple.com/videos/play/wwdc2026/8012/)
- Keep it the same across platforms. [HIG, App icons](https://developer.apple.com/design/human-interface-guidelines/app-icons)

From icon designers:

- Five qualities: scalability, recognisability, consistency, uniqueness, no words. [Flarup, designing better app icons](https://www.smashingmagazine.com/2017/01/designing-better-app-icons/), [Shopify interview](https://www.shopify.com/partners/blog/app-icon)
- Look at what the category already does and do not add one more of the same. A single glyph on a one-colour background is a hard way to be unique. Colour can move a familiar idea somewhere new. Remove detail until the idea breaks, then step back. Avoid thin lines, low contrast and complicated metaphors. [same sources](https://www.smashingmagazine.com/2017/01/designing-better-app-icons/), [interview](https://mobilegamer.biz/how-to-make-an-iconic-icon/)

From the other platforms:

- Windows: one element, no more than two metaphors. [Windows app icon design](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-design)
- GNOME: unique for each app. [GNOME app icons](https://developer.gnome.org/hig/guidelines/app-icons.html)
- Flathub: neither too detailed nor a flat one-colour symbol. [Flathub quality guidelines](https://docs.flathub.org/docs/for-app-authors/metainfo-guidelines/quality-guidelines)

Common failures, gathered from the sources above: too many elements; a generic category metaphor used alone; thin details that vanish at small sizes and under glass; text; low contrast; an icon that depends on colour to be recognised.

How the category looks. I pulled App Store search results for the plain terms voice recorder, dictation, voice to text and ai note taker (US store, 3 December 2026, public search API) and laid the icons out side by side:

- Recorders: almost all are a capsule microphone or a row of vertical waveform bars, in red, black and white, often with a red dot or the letters REC.
- Dictation and voice to text: mostly white waveform bars or a white microphone on blue or on a blue to purple gradient; speech bubbles with bars inside; letter marks.
- AI note takers: the same, plus sparkle stars and purple gradients.
- Plain geometric marks are rare: one blue glass disc and one mark of two squares in the samples.
- A catalogue of app icons by motif counts 126 apps under waveform and 333 under microphone. [waveform](https://iconinspo.com/icons/waveform), [microphone](https://iconinspo.com/icons/microphone)
- Apple's own recorder icon moved from a microphone to a waveform. [Voice Memos logo history](https://logos.fandom.com/wiki/Voice_Memos), [interface history](https://interfacelineage.com/ios-voice-memos)

Conclusion: in this category a microphone or a waveform says what the app is but not which app it is. A mark made of a few solid blocks would stand apart, as long as it stays one idea and is not a single flat glyph on a plain colour.

---

## 6. Signs and semantics

### 6.1 Media control signs

| Meaning | Shape | Standard number | Unicode | Source |
| --- | --- | --- | --- | --- |
| Play | triangle pointing right | IEC 60417-5107B | U+23F5 | [Media control symbols](https://en.wikipedia.org/wiki/Media_control_symbols) |
| Pause | two vertical bars | 5111B | U+23F8 | same |
| Stop | square | 5110B | U+23F9 | same |
| Record | circle | 5547 | U+23FA | same |
| Fast forward | two triangles | 5108B | | same |
| Next, previous | triangle with a bar | 5861, 5862 | | same |
| Eject | triangle over a bar | 5459 | | same |

These numbers come from the encyclopedia page, which cites ISO 7000, IEC 60417 and ISO/IEC 18035. I did not read the IEC database itself, so treat the numbers as **secondary**.

### 6.2 Safety sign shapes and colours (ISO 3864-1)

| Shape | Meaning | Colour |
| --- | --- | --- |
| Circle with a diagonal bar | prohibition | red |
| Circle | mandatory action | blue |
| Equilateral triangle | warning | yellow with black |
| Square or rectangle | safe condition | green |
| Square or rectangle | fire equipment | red |

Sources: [ISO 3864-1](https://www.iso.org/standard/51021.html), table text from a [draft copy](https://unece.org/DAM/trans/doc/2001/ac10c4/ST-SG-AC10-C4-2001-30a1e.pdf), and the same scheme in [UK safety sign rules](https://www.hse.gov.uk/WORKPLACETRANSPORT/safetysigns/index.htm).

### 6.3 Where the two systems collide

This matters for a kit made of exactly these shapes.

- Circle: record in media, mandatory or prohibition in safety signs.
- Square: stop in media, safe condition (green) or fire equipment (red) in safety signs. A red square for stop is normal in recorders and has no safety meaning there.
- Triangle: play when it points right, warning when it points up. Direction is what tells them apart, and the warning sign also carries a mark inside. [Media control symbols](https://en.wikipedia.org/wiki/Media_control_symbols), [ISO 3864-1](https://www.iso.org/standard/51021.html)
- A stop square reads as stop only among other media signs. [GNOME UI icons](https://developer.gnome.org/hig/guidelines/ui-icons.html)

### 6.4 States with no standard media sign

- Processing: no media standard sign. Apple suggests the Rotate, Pulse, Breathe and Variable Color effects for activity that is under way. [HIG, SF Symbols](https://developer.apple.com/design/human-interface-guidelines/sf-symbols) Windows asks for no long-running animation in the notification area, so there the busy state has to be a still image. [Notification area guide](https://learn.microsoft.com/en-us/windows/win32/uxguide/winenv-notification) One app shows three dots while transcribing. [example](https://wrapscribe.com/docs/features)
- Success: a check mark. Apple's standard icon for Done is `checkmark`. [HIG, Icons](https://developer.apple.com/design/human-interface-guidelines/icons)
- Warning: a triangle pointing up with a mark inside, yellow with black. [ISO 3864-1](https://www.iso.org/standard/51021.html) Material's filled warning glyph is the same shape. [source file](https://github.com/google/material-design-icons/tree/master/src/alert/warning)

### 6.5 Colour is never the only signal

- WCAG 1.4.1: colour must not be the only visual way to convey information. A lightness difference of 3:1 or more can count as a second cue. [Understanding 1.4.1](https://www.w3.org/WAI/WCAG22/Understanding/use-of-color.html)
- Apple: convey information with more than colour, for example with distinct shapes or icons. [HIG, Accessibility](https://developer.apple.com/design/human-interface-guidelines/accessibility)
- Apple: do not rely on colour alone, and remember that red means danger in some cultures and something good in others. [HIG, Color](https://developer.apple.com/design/human-interface-guidelines/color)
- Microsoft says the same for app icons and keeps red, yellow and green for status in the notification area. [Windows app icon design](https://learn.microsoft.com/en-us/windows/apps/design/style/iconography/app-icon-design), [Notification area guide](https://learn.microsoft.com/en-us/windows/win32/uxguide/winenv-notification)
- For the kit this means each state gets its own shape first (circle for record, square for stop, two columns for pause, triangle for play) and colour second.

### 6.6 Platform names for these signs

- **Unverified** (from memory, the fetched pages were cut off before these lists): freedesktop icon names `media-record`, `media-playback-start`, `media-playback-pause`, `media-playback-stop`, `dialog-warning`, `process-working`. [Icon naming specification](https://specifications.freedesktop.org/icon-naming-spec/latest/)
- **Unverified** (from memory): SF Symbols `record.circle`, `stop.fill`, `pause.fill`, `play.fill`, `exclamationmark.triangle`. `checkmark` is confirmed in Apple's standard icons table. [HIG, Icons](https://developer.apple.com/design/human-interface-guidelines/icons)
- **Unverified** (from memory): on iPhone, with Differentiate Without Colour switched on, the orange microphone dot is drawn as a square.
- **Unverified** (from memory): the general warning sign is ISO 7010 W001.

---

## Everything marked unverified, in one place

1. Fluent System Icons drawn sizes (16, 20, 24, 28, 32, 48).
2. The frames Microsoft recommends inside a Win32 `.ico`. Confirmed instead: Microsoft's bare minimum (16, 24, 32, 48, 256) and Tauri's requirement (16, 24, 32, 48, 64, 256).
3. The full list of hicolor size directories.
4. Apple's icon grid measurements (820, 512, 204 px circles, corner figures), which come from a third party.
5. The two-glyph tray rule on Windows as an official rule. It is practice.
6. Menu bar recording behaviour of the best-known Mac apps. Only smaller apps' own pages were found.
7. IEC 60417 numbers, read from an encyclopedia page and not from the IEC database.
8. freedesktop and SF Symbols names for the media and status signs, the `gearshape` symbol for Settings, the square microphone indicator, ISO 7010 W001.
9. Every row of the keyline table in 1.3 and the radius and gap figures marked Derived. They follow the sources' rules but are my arithmetic and need a blur test.
