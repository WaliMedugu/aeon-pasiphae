# Pasiphae brand: Vellum

Pasiphae is an agent that uses your phone for you, often for people who can't easily see or reach the screen.
The brand has one job: **make handing over your phone feel calm and accountable.** Every choice below plays
one tension, *a human hand holding a capable machine*: paper against precision, serif against sans, a brushed
mark against a strict grid.

## Principles

- **Calm.** Nothing glows, pulses or competes. Motion exists only to say what Pasiphae is doing.
- **Plain-spoken.** Say what happened and what's next, including when it failed. No hype, no "magic".
- **Accountable.** Anything that sends, buys or deletes waits for your OK, and the design makes that wait obvious.
- **Beside you, not ahead of you.** Pasiphae explains as it goes; you can stop it in one move from anywhere.

## Mark

A crescent moon (Pasiphae is a moon of Jupiter) painted in **one brush stroke**: the brush enters at the upper
tip, swells round the back of the moon, and runs dry toward the lower tip, where bristle streaks break the ink.
Every edge wobbles slightly, so it reads as painted, not plotted. Below about 40px the streaks are left out.
Source of truth: `crescentPath()` in `app/lib/ui/mark.dart`; the launcher icons and the status-bar vector are
generated from it by `app/test/render_brand_icon_test.dart`.

| Use | Form |
|---|---|
| In the app, beside the wordmark | Woad crescent on vellum (`Crescent`) |
| Launcher, small sizes, sign-in | Vellum crescent on a woad tile (`LogoTile`) |
| Status bar | Monochrome crescent (`ic_stat_pasiphae.xml`) |
| Presence | The crescent with a satellite (your agent) in orbit (`PresenceOrb`) |

The presence mark is still while Pasiphae waits. While it acts, the crescent's edge **boils**: it redraws at about
8 frames a second, the way hand-drawn animation shimmers between drawings. Paused, the moon turns ochre and the
full moon's outline is held around it. With "remove animations" on, every state is a still drawing.

## Colour

Named after a desk, not a server room. About 80% of any screen is neutral; woad is a signal, not a fill.
Two palettes, day and night; the app follows the phone unless you pick one in Settings › Appearance.

| Token | Day | Night | Role |
|---|---|---|---|
| Vellum | `#F7F5F0` | `#1C1B19` | The page. Never pure white or pure black. |
| Sheet | `#FFFDFA` | `#262522` | Cards, sheets, the island |
| Linen | `#EFECE4` | `#2D2C29` | Panels, your chat bubble, filled controls |
| Hairline | `#DDD8CC` | `#3A3833` | Every edge. No shadows. |
| Carbon / ink | `#1C1B18` | `#F3F1EA` | Text; primary buttons (inverse fill) |
| Ink soft / faint | `#57544C` / `#74716A` | `#B8B4A9` / `#8F8B81` | Secondary text (4.5:1 or better) |
| **Woad** | `#3F4FA0` | `#95A3E6` | Pasiphae itself: the mark, send, the driving line |
| Moss | `#4A7340` | `#93BB84` | Ready, done |
| Ochre | `#9E5F0E` | `#DDA552` | Needs you: approvals, pause |
| Brick | `#AD3A2D` | `#E58A7C` | Stopped, failed |

The app icon and logo tile always use the day woad `#3F4FA0` with a vellum crescent.

## Type

Two voices, so you can always tell who is speaking.

- **Source Serif 4** (OFL): Pasiphae speaking. Replies, screen titles, the wordmark, the approval question.
- **Geist** (OFL): the interface and you. Buttons, lists, your own messages.
- **Geist Mono**: times, IDs, step counts.

Sentence case everywhere. No all-caps labels, no tracked eyebrows.

## Icons

Phosphor, Light weight (MIT): rounded caps and a slightly hand-made geometry that sits with the serif.
Regular weight marks a selected item. Icons are bare: never in coloured circles. One map: `app/lib/ui/icons.dart`.

## Structure

The app is laid out like a conversation app. **The chat is home.** Everything else is in the sidebar:
New task, Chat, Status, Activity, Apps, Learned routes, Settings, what you asked recently, and you at the bottom.
The top bar's centre reads "Pasiphae · Ready ⌄"; tapping it opens the status sheet with Pause, so stopping
Pasiphae is always one tap from the main screen. Detail pages push in with a back arrow and a centred title.

## Surfaces and layout

- Ground is vellum; cards are sheet with a 1px hairline, 16px radius. Controls 10–12px radius, inputs 14px.
- The one most important thing on a screen may be an inverse **carbon card** (`PaperCard`).
- Primary action is carbon on vellum. Colour is never used just to make a button louder.
- Chat: your message is a linen bubble in sans on the right; Pasiphae's answer sits on the page in serif, no bubble.
- The island, the assistant bar and the approval prompt are opaque paper, so text reads over any app.
- While Pasiphae drives, one woad line runs around the screen's edge. That line means "Pasiphae has the controls".

## Voice

| Do | Don't |
|---|---|
| "Sent. Maya has it." | "Message successfully delivered! 🎉" |
| "I couldn't find the Uber app. Is it installed?" | "Oops! Something went wrong." |
| "This will send money. Approve?" | "Ready to complete your purchase?" |
| "Paused. Nothing will be touched until you resume." | "Pasiphae is taking a break 😴" |

Short sentences, plain verbs, the result first. Say what it did, what it didn't, and what it needs from you.

## Relationship to Claude

Pasiphae is built on Claude and works with your own Claude account, and the design learns from how Anthropic
builds Claude. It is its own product: it never uses Claude's or Anthropic's marks, fonts or signature colour, and
never implies it is made or endorsed by Anthropic. Say "works with Claude" or "built with Claude"; never
"by Anthropic" or "Claude's phone app".
