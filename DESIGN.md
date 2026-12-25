# Conduit design language: Conduit Dot

Conduit is a small family of Omarchy bar widgets (VPN today, SSH tunnels next). This page is what makes them look and behave like one thing. Follow it in every Conduit plugin.

**Conduit Dot** is the foundation: the **dot is the signature**, and **precision is kept where a value is read**. Numerals, icons, the status light and the texture of the chart are made of dots; words are set in a sans and measurements in the bar's monospace. The chart line, the axes and all running text are exact vector shapes and normal type. The full design system (tokens, components, mock-ups, 100 dot icons, motion) lives in the design files; this page is the part that has to hold in code.

## Principles

1. **Dots mark, precision reads.** Use dots for the big number, icons, the status light and chart texture. Never set body text, labels or the chart line in dots.
2. **Theme-native.** Colours and radii come from Omarchy only; words use Adwaita Sans, measurements the bar's monospace. Never write a hex colour. The look is black, white and one red, mapped to the active theme (below).
3. **One red.** The urgent colour appears on exactly three things: the fault light, the lost band and restart marks in the chart, and the single dot of the fault banner. Nowhere else.
4. **Surfaces, not outlines.** Controls are soft ink fills (7 to 24 %), never borders; the only ring is a 1 px ink ring on the field that has the keyboard focus. One solid element per view: the primary pill button. A selected range is a slightly stronger tint.
5. **Quiet.** Short labels, sentence case (short labels of three words or fewer may be UPPERCASE). At most one line of help under a control.
6. **Two kinds of motion.** Dots are *stepped* (a display refreshing, whole ticks of 120 ms, never eased). UI geometry uses short ease-out transitions. Nothing runs while the popup is closed.
7. **Say what went wrong and what to do**, not just "failed". Destructive actions live apart, behind a divider and a two-step confirm.

## Layout

The layout follows the design system's `FOUNDATION.md`, "Layout": one popup width (351 units), 15 of padding, gaps on the 3 px scale, and rows that belong together on one rounded surface. `scripts/layout-check.sh` (run by `scripts/check.sh`) fails on the width and the spacing scale.

## Theme: tokens only

| Role | Omarchy token | Use |
|---|---|---|
| `ground` | `Commons.Color.background` | Panel background |
| `ink` | `bar.foreground` (fallback `Commons.Color.foreground`) | Text, line, lit dots |
| `dim` | 65 % `foreground` over `background` | Secondary text, axes |
| `dot-off` | `foreground` at 16 % | Unlit dots, grid rules |
| `signal` | `bar.urgent` (fallback `Commons.Color.urgent`) | The three red uses above |
| radii, spacing, type | `Style.cornerRadius`, `Style.space(n)`, `Style.font.*` | All sizes |

The accent colour is no longer used for state. Connected is shown by the status light and the numeral, not by a coloured row.

## Dots

- Pitch 6 px for chart texture, 7 units for the detail numeral. Lists and headers write numbers as text. Bar icons are square 1 px dots (14 x 14), so they stay sharp at their size. Never scale to a non-multiple: dots blur.
- Numerals are our own 5 x 7 bitmaps (`Glyphs.js`). Nothing's Ndot font is proprietary and is **not** used or imitated pixel for pixel.
- Icons are 11 x 11 (`Glyphs.js`, 100 icons in six groups). Lit dots use `ink`; secondary icons use `dim`. Never `signal`, except `fault`, `warning` and `shield-alert` while they stand for a live fault.
- A change of numeral or icon **morphs dot by dot** (see Motion).

## Components

Shared kit (`Conduit*.qml`, pinned by `ui.lock`, see "Sharing the kit"):

| Component | Use it for |
|---|---|
| `ConduitEmptyState` | Loading, empty and error views (kit v8). `kind`, `icon`, `title`, `hint`, `actionText`, `action()`. |
| `ConduitIcon` | A line icon (kit v11): `name` is a key of `Glyphs.LINE_ICONS`; anything else falls back to dots. |
| `ConduitSurface` | The rounded fill shared by the rows of a group (kit v11): `first`, `last`, `hot`, `selected`. |
| `ConduitIconButton` | Round line-icon button; `active` fills it. `busy` turns the icon while the work it started runs (kit v8). |
| `ConduitHeader` | The top line of a view (kit v12): title, short status, icon buttons; `backText` makes it a drill-down header. |
| `ConduitRow` | A list row on its surface (redrawn in kit v12): `title`, optional `detail` line, `value` and `meta` at the right, `mark`, a switch. Children are the extra actions, shown on hover or keyboard selection. `below` adds content to the same surface. |
| `ConduitFieldRow` | One line of a form on its surface (kit v12): label left, bare field, optional second field as a child. |
| `ConduitMessage` | The line below a list or form (kit v12): `error` adds the red mark, `actionText` a button. |
| `ConduitSectionLabel` | The muted title above a group (kit v9). |
| `ConduitSwitch` | On/off. `checked`, `busy`, `toggled()`. |
| `ConduitButton` | Pill actions. `primary` = the one solid ink button, default = soft tint, `danger` looks like the default (the confirm step warns), `quiet` is text only (kit v9). |
| `ConduitField` | Single-line input: soft fill, 1 px ink ring only while focused. |
| `ConduitToggleRow` | A setting: title, explanation, a switch. `surface` puts it on its group's surface (kit v12). |
| `ConduitSlider` | A value on a line of dots (kit v5). Unipolar or bipolar; steps, never eased; `released(value)` once per gesture. |
| `ConduitSegmented` | One of 2 to 4 options on a pill track; the selected pill slides in 140 ms. `options`, `value`, `changed(value)`. Fills the `width` it is given (kit v12). |
| `ConduitEqColumns` | An equalizer as dot columns, -range to +range dB. `bands`, `committed(index, db)`. |
| `ConduitBattery` | Dot numeral plus a ten-dot gauge. Charging blinks the next dot, low turns the dots into rings (never red). |
| `ConduitBarIcon` | The bar icon, in dots (kit v7). `icon` is a key of `Glyphs.BAR_ICONS` (14 x 14 square dots at a 1 px pitch, kit v9). One icon per state (shield-off, shield-on); the dots morph, the colour never changes. Needs `Glyphs.js`. |
| `ConduitIconButton` | Round icon button for popup headers and rows with a line icon (`icon` = key of `Glyphs.LINE_ICONS`). 10 % tint on hover, 16 % pressed, no outline. |

Dot components (part of the pinned kit from version 3; `Glyphs.js` is pinned by `ui.lock` too from version 7):

| Component | Use it for |
|---|---|
| `ConduitDotMatrix` | A grid of dots that morphs between patterns. The base of the two below. |
| `ConduitDotNumeral` | A number in 5 x 7 dots with fixed slots, right aligned. |
| `ConduitDotIcon` | An 11 x 11 icon by name. |
| `ConduitStatusLED` | `up`, `connecting`, `down`, `fault`. Breathes only while `ambient` is true. |
| `LatencyChart` | The line chart: 40 px y-label gutter, dotted grid and fill, lost band, restart marks, hover tooltip, scroll and glide on new data. |
| `Spark` | 40 x 24 latency line for a list row. |

Data for the charts comes from `Model.hist*` (pure functions, unit-tested): one probe per refresh, 1-minute buckets for 24 h, raw samples for 15 min, saved to `~/.local/state/omarchy-conduit/history/<uuid>.tsv`.

## Views

**Popup.** 351 units wide, at most 552 high. Views: *list*, *detail*, and the drill-downs *settings*, *add*, *code*. A drill-down starts with a back arrow and the item's name. Esc goes back one level.

**List.** Every connected VPN has its own surface: status light, name, address and time online, latency, switch. When it is the only one, its last hour is drawn below. A fault puts a red mark there, says so in words and offers `Reconnect`. The other VPNs share one surface, one line each. With nothing connected, the last used VPN comes first. The key and settings buttons appear on hover or keyboard selection. Clicking a row opens its **detail**; only the switch (or Enter on a selected row) toggles.

**Detail**: back, name, settings; the latest latency in dots with status light and state; range control (15 min, 1 h, 24 h), chart and two totals (lost %, restarts, both follow the range) on one surface; one button: `Connect`, `Reconnect`, or `Reconnect now` on a fault. A fault says that the tunnel is up but nothing passes, and that Conduit reconnects automatically.

**Chart rules.** Scale 0 to 1.5 x p95, rounded up to 10 ms. Lost samples break the line and draw a red dot band (at least 14 px wide). A restart is a dotted red rule with a dot on top. No data: "Collecting data..." and no line. A gap with no measurement is not a fault.

**Settings view.** Fields on one surface, switches on the next, then one line: `Delete` as quiet text ("Sure? Click again"), `Save`, and the primary `Save & Connect`. WireGuard has no login, so it shows no login fields.

**Status and errors.** One message below the list or form, with a red mark for errors and a way to the settings of the VPN it is about. Notifications repeat important failures.

**Bar icon.** One glyph, static always (a fault is shown by shape, never by animation, so an idle bar costs nothing). Full opacity when active, 70 % idle, 50 % busy. Tooltip starts with `Conduit · `.

| Plugin | Glyph |
|---|---|
| VPN | shield |
| Tunnel | arrows |

## Motion

- Durations always go through `Style.duration(ms)` (0 when the user turned animations off). Ease-out only, no bounce, nothing over 300 ms, exits shorter than entrances (about 180 in, 120 out). Scale starts at 0.95 to 0.97, never 0.
- **Dot morph.** Only dots whose state differs change. Each shrinks to 0.4 for one tick (60 ms), then lights or goes dark in its new state. Columns start left to right 40 ms apart, 280 ms at most in total. A new value restarts from what is on screen, so fast values never queue. No crossfade for numerals or icons.
- **Chart.** New data scrolls the line left by the slots added, and slots that kept their place glide to the new value and the new scale: 280 ms ease-out.
- **Ambient light**, only while the popup is open: the connected light breathes in four steps of 700 ms; connecting turns one eighth per 125 ms; a fault steps out and back. No glow on a fault.
- **States.** Row hover 90 ms, press 80 ms in and 120 ms out. Buttons scale to 0.97 on press. Focus ring is instant.
- **Reduce Motion** (`omarchy toggle animations`): every animation becomes an instant change and nothing breathes.

## Accessibility

Chart and numeral expose their value as accessible text. Every control reaches by keyboard, with a visible focus ring. Never carry meaning by colour alone: a fault has a different light shape, a text label and a banner.

## Migration status

Done in both plugins: monochrome rows (60 px, no accent tint or bar) with a status light, the restyled kit (`ConduitSwitch`, `ConduitButton`, kit version 2), no red text (errors are bold ink), and the bar icon without the accent colour. The VPN plugin also has the detail view and chart. Still to do: text fields and the settings layout (spacing only), the optional `appearance: theme | nothing` setting,.

## Copy

- Sentence case. No trailing period on labels and buttons.
- Ellipsis (`...`) only for actions that open another step or are in progress.
- Every string is in `i18n/<language>.json` (reference: `en.json`), keys named `area.name`, placeholders `%1`. Never glue translated fragments into a sentence.

## Security rules

- Secrets travel through the environment or a `0600` temp file, never through an argument you control, and are deleted right after use.
- Never commit profiles, hostnames, addresses, keys or logs. Screenshots use made-up data.
- Network access only to what the user configured. No telemetry.

## A Conduit plugin

```
manifest.json        id: conduit.<name>, author: andriar, license: MIT
Panel.qml            the widget and its popup
Conduit*.qml         the shared UI kit (a verified copy)
ui.lock              version and SHA-256 of the kit files
i18n/en.json, id.json
scripts/check.sh     manifest, translations, kit lock, secret scan
docs/                screenshots (made-up data only)
README.md            same sections as the VPN plugin: features, requirements, install, using it,
                     security and privacy, troubleshooting, roadmap, contributing, license
```

Repos are named `omarchy-conduit-<name>` and tagged with the topics `omarchy` and `omarchy-conduit`. `main` is protected and the `check` workflow is required.

## Sharing the kit

`omarchy plugin add` clones a repository without submodules, so the kit cannot be a submodule. Instead each plugin carries a copy that is **pinned and verified**:

```bash
scripts/sync-ui.sh          # copy the kit from main (or: scripts/sync-ui.sh <tag>)
```

`sync-ui.sh` downloads `ui.lock` and the components, checks every SHA-256, and only then writes the files. `scripts/check.sh` fails if a local `Conduit*.qml` no longer matches `ui.lock`, so copies cannot drift unnoticed.

To change a component: open a pull request in `omarchy-conduit-vpn`, run `scripts/ui-lock.sh <new version>`, merge, then run `scripts/sync-ui.sh` in the other plugins.
