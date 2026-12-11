# Radio Monitor designs

Live canvas (private to the owner): https://claude.ai/artifact/RgHrL9tf51FhptvNcAcFg8

These files are the canvas source as of 2026-12-11, kept here so Phase 4 can build from them. The canvas is the place to comment and edit; re-copy after changes.

| File | What it shows |
|---|---|
| `Main.dc.html` | Menu-bar icon: Off, Starting, Monitoring NR on, Monitoring NR off, Needs attention, in light and dark menu bars |
| `Panel.dc.html` | The menu-bar panel while monitoring (interactive: profiles, NR toggle, strength, hold to compare) |
| `PanelStates.dc.html` | The panel's top section in all eight states from spec section 6.4 |
| `Settings.dc.html` | Settings window: Devices, Profiles, Noise reduction, General, About |
| `FirstRun.dc.html` | Pre-permission explanation, and "no radio interface found" |
| `AppIcon.dc.html` | App icon at four sizes |

Design decisions made here (not in the spec):
- Icon: one antenna mark; state changes the drawing (hollow tip, dashed arcs, filter badge, warning badge), never colour alone.
- Status marker in the panel: square = off, dashed ring = starting, filled circle = monitoring, triangle = needs attention.
- Accent colour #0066CC (system-blue family, passes 4.5:1 with white text).
- Noise-reduction model costs shown in Settings use the spike's measured numbers on this Mac (about 12% and 23% of one core).
