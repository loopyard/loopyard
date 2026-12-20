# Getting in: every flow, in one place

How a person or a device gets into a Loopyard, what each screen says, and
the way out of every dead end. The pages are built from `LoopyardWeb.Flow`
and `LoopyardWeb.Asking`, so a change to how a step, a code or an approval
looks is made once.

## The picture people need

People get lost when the picture is fuzzy, so every page keeps to this one.

- **Loopyard runs on one computer.** That computer has a name ("studio").
  Pages call it by its name, or "your Loopyard". Never "the server", and
  never "this machine": the page is as often read on a phone. The name is
  one, from one place (`Loopyard.name/0`): the computer's name, unless the
  Loopyard was given one of its own. Home, the column, every page here,
  a machine's request, Terminal on that machine and the app's list of
  servers all say it; Home said "Loopyard" until 2026-12-19, which read as
  a second Loopyard beside the one the machine flow named.
- **Devices sign in to it.** A device is a phone, a tablet or a computer.
- **A device gets in by being allowed**, on a device that is already signed
  in. No link, code or address lets anyone in by itself.
- **The app, once in, stays in.** A session belongs to one address, and
  the computer is not its address: it is its key. A signed-in app is given
  a pass (`LoopyardWeb.Pass`), keeps it in that device's own keychain by
  the computer's key, and shows it at any other address that presents that
  key, where it is given a new session. So the app moves between home and
  the relay with nothing to allow, and the same copy of the app is one
  device here. A pass is for the one copy of the app it was given to, and
  never makes a device: every device, the person's own others included,
  is allowed once by hand. Removing an app's device takes its pass back. A browser is
  never given a pass and never signed in by one.
- **Remote access is a switch.** On, the Loopyard app reaches the computer
  from any network. It adds nothing else to learn.

The sign-in page does not say the computer's name: whoever reads it has not
been let in.

What happens after a device is in (staying signed in at any address,
direct or through the relay, the six digits) is `plans/staying-connected.md`.

## The flows

| # | Who | Starts at | Ends with |
|---|---|---|---|
| 1 | First owner | The link printed in the terminal | Name, an account (Claude or Codex), first agent |
| 2 | You, another device, with the app | Add a device, **Loopyard app** | Allow, on Add a device |
| 3 | You, another device, in a browser | Add a device, **Web browser** | Allow, on Add a device |
| 4 | A device already showing a code | Add a device, **Enter a code** | Allow, on Add a device |
| 5 | Someone else | People, Make an invitation link | Their name |
| 6 | Owner, reach it from anywhere | Remote access, Turn on | Flow 2 |
| 7 | The app at home, going anywhere | Nothing: the app finds the relay by itself | Nothing: its pass signs it in |
| 8 | Another Mac, to run agents (a machine) | Machines, Add a machine | Allow, on Add a machine or wherever it is shown |

Add a device is reached from Home, Settings, your own page under People,
and Remote access. Nothing else adds a device. `/connect` redirects to it.

### 2. The app (`/devices/new`; `/people/devices/new` still opens it)

1. Connect the Loopyard app on another device: one code, and under it the
   link to copy (in the app, to share as well: the system's share sheet).
   One line says what to do: scan the code, or send the link. Nothing asks
   whether the other device is a phone or a computer. A line under it says
   it needs the app, with where to get it. The app asks before connecting
   and shows the end of the key; the page shows the same ending.
2. Allow it here: the app shows six digits as tiles, and the page shows
   the same tiles (`Flow.code`) beside Allow, with Not mine. The person
   compares the two screens; nothing is typed. Allow names the card's own
   code, never its place in the list, and waits a moment after a card
   appears or moves (`Asking.entry/3`, `Asking.gone/2`), so a card that
   slides under a finger is not the one allowed.

A device that is not signed in (`WelcomeLive`) says where it is
connecting first: the address it used, direct or through the relay, and
the end of the key that answered (`Flow.server`). It asks for a code only
when the person presses Connect, and signs in by itself once allowed.
The request is the device's, not the page's: a ticket in its session
(`waiting`) makes a page that comes back after a lock, a network change or
a second tab the same request with the same code, and an Allow that came
while it was away signs it in when it returns (`Pairing.resume/2`).
Under it, Trouble connecting (`/welcome/trouble`) shows what the server
sees of the device (for the app: whether it was allowed before and
brought its saved sign-in), other ways to connect, and `loopyard open`.
Every step of a device's way in is kept in `<home>/logs/sign-in.log`
(`Loopyard.SignInLog`), with no pass, session or code in it. What
strangers can cause (a refused pass, a code asked for) is cut short and
written at most 120 a minute, so nobody can flush the log by sending
requests.

The link is `loopyard://connect` with the address and the key. The address
is the relay's when remote access is on, else this network's. The app keeps
only the address, so its sign-in page announces itself on
`Asking.topic/0`; apps that asked before the page opened are listed too
(`Pairing.from_app/0`).

### 3. A browser (`?with=browser`)

1. Open the link on the other device (code, or copy and send).
2. Get past the browser's warning. The link goes first to a page served
   over plain http by this Loopyard (`LoopyardWeb.Guide`), which shows the
   three warnings and what to press. It needs no internet.
3. Allow it here.

Each step is ticked when it really happens. A step that is done folds to
its name, so the one happening now is on screen.

Same network only. The relay carries no browser.

### 4. This browser, in the app (`/app`, "Launch the app")

"Open in the app" is at the foot of the agents column on every page and on
Home, in a browser only (`browser-only`; the app is never shown it). It goes
by `/app/here`, which takes the page it was pressed on from the browser, to
`/app?at=<page>`: get the app, then one button. The button is a connect link
whose `page` is a one-time device link with `?to=<page>`, so the app opens
signed in as the person, where they were, with nothing to allow. The page
hears the sign-in (`{:link, :signed_in, device}`) and says so. A browser
cannot tell whether the app is installed, so the page tries it as it opens
(`Launch` in app.js) and goes by what happens: the window losing the keys,
or the app arriving at its link. Neither within three seconds, and it shows
Get the app with the button to launch by hand.

### 8. A machine (`/machines/new`)

A machine is not a device: nobody signs in on it. It runs agents for this
Loopyard with its accounts. It gets in the same way, though: by being
allowed, with the same card and the same words.

Nobody needs to know a word for the command: the page speaks of adding a
Mac, the Mac asking to join, and Allow or Not mine, the same pair a device
asking gets.

1. Run this in Terminal on the Mac you are adding: the command is there
   as the page opens, with Copy (and in the app, Share, for AirDrop or
   Messages) and one sentence on how it gets there (Universal Clipboard
   between an iPhone and a Mac with the same Apple Account). It is the
   owner's one live command for a new machine (`Machines.command/1`): a
   reload, a reconnect, a second tab or another device shows the same one
   and never cancels the one just pasted; a new one is made only when
   there is none, it was used or it ran out, and one that runs out with
   the page open is replaced by itself. Opened again while that Mac asks,
   the page is at Allow with its card. When it is fetched the step says
   Loopyard is downloading on that Mac.
2. Allow it here: the request arrives by itself as a card
   (`Asking.cards/1`), one glance: "<Mac> is asking to join <Loopyard>",
   one line of facts (model, macOS, "Direct, from <address>" or "Through
   the relay", when), and one quiet line "Its key ends XXXXXXXX, as
   Terminal there shows." Allow (after a moment, as for a device) or Not
   mine. The key's end is a second look, not the check: the command is a
   secret only the owner was shown, and the request is bound to the key
   that asked. (A device's card keeps its code as tiles and its question:
   anyone can ask to connect, so there the code is the check.) Joined, the
   page's primary is Start an agent on <name>
   (`/agents/new?machine=<id>`), which opens the form on that machine with
   its folder box taken and at `~/`; then Open <name> and Add another.

The terminal says the same from the other side: curl's progress bar,
installed, "Asking to join <Loopyard> as <name>. Allow it on <Loopyard>,
on a device where you are signed in: it shows there now", "This Mac's key
ends  XXXXXXXX", and that it waits up to an hour and carries on by itself;
then "Allowed.
<name> is now a machine of <Loopyard>" with the next step, or "Not
allowed. Nothing was added" / "Nobody allowed this Mac within the hour",
each with the `rm -r` that removes what was installed.

A machine asking is shown on Add a machine (the request of that page's
command), on Machines above the list, at `/machines/asking`, on a machine's
own page when its "Set up again" line asks, and at the top of the column
on every owner's pages, as a device asking is. On a phone, where the column
is not beside the page, the column's own rows are drawn over Home and the
places' pages (`AskingLineLive`), for a device asking as for a machine,
leading to the same pages. A member sees the card with "Waiting for an
owner to allow it" and the owners' names.

Removed later, a machine is told: its runner logs "<Loopyard> removed this
Mac.", forgets its key, stops, and takes itself off what starts it at login
(or, started by hand beside a login item, says the one command that does).
One whose key the Loopyard does not know (removed while away, a Loopyard
restored from before it joined) says so once in plain words and asks again
every five minutes. The new-agent form for a machine elsewhere says in one
line that the folder must already be on that Mac: Loopyard does not copy or
clone projects between machines; each is set up there by hand.

## What can go wrong, and the way out

| Where | What happened | What the screen offers |
|---|---|---|
| Add a device | Loopyard listens on its own computer only | The command to start it with `--lan`; for the app, a link to remote access |
| Add a device, browser | The link is ten minutes old | "That link ran out", **Show a new code** |
| Add a device, code | Nobody is showing those digits | Says so; type again |
| Add a device | Two devices ask at once | Both listed with their codes, and a warning to allow only the one in hand |
| Add a device | The device was already signed in | Says as whom; how to switch person |
| Guide page | The code is used or old | Open Add a device again and scan the new code |
| Guide page | Safari stays put, or it is not Safari | "Stuck?": reload; what Chrome and Firefox call the buttons |
| Sign-in page | Refused on the other screen | **Ask again** |
| Sign-in page | Too many devices waiting | **Try again** |
| Sign-in page | Signed out from elsewhere | Says nothing was lost, then how to sign in |
| Sign-in page | A browser at the relay's address | Use the app; where to start. No code, nobody asked |
| Any link | Used or too old | Three cases: it was yours, it was not you, it is your own Loopyard |
| Remote access | Relay not answering, or not found | Says which; keeps trying by itself |
| Remote access | No place on the relay yet | The key to send, and to whom |
| Remote access | Name taken or refused, wrong relay key | Turn off, turn on with another |
| Remote access | Turning it off while it is on | Asked first: what is cut off, and that it can only go on again at the computer or on its network. Through the relay it is the device in hand that is cut off, and the word "disconnect" is typed. Keep it on is the filled button |
| The app | The key at the address is not the one it knows | The app refuses and shows both endings (apps repo) |
| The command, in Terminal | It was used, ran out or was mistyped | The server's own words: it works once, for an hour; open Add a machine for the next one |
| The command, in Terminal | The key does not match (someone else answered) | curl's "public key does not match pinned public key"; nothing was sent |
| The command, in Terminal | Run on a second Mac | "That command was already run on another Mac" |
| Add a machine, Machines | Two machines asking at once | Both listed, and a warning to allow only the one whose ending Terminal shows |
| Add a machine | Reloaded, reconnected, opened on another device | The same command; at Allow if that Mac already asks |
| Add a machine | The command ran out with the page open | The next one in its place, by itself |
| Runner log | The machine was removed | "<Loopyard> removed this Mac."; it stops and is not started again |
| Runner log | Its key is not known there | Said once; asks again every five minutes |
| Terminal | Not mine pressed | "Not allowed", nothing runs or asks, and what to remove |
| Terminal | Nobody answered within the hour | It says so; show a new command to ask again |
| Terminal | The server unreachable while it waits | Said once; it keeps trying until the request would have run out |
| Add a machine, as a member | Only owners add or allow | The owners' names |

## The parts

| Part | What it is |
|---|---|
| `Flow.page` / `Flow.head` | The page a device that is not signed in sees: the name, one column, one heading |
| `Flow.steps` / `Flow.step` | Numbered steps; given `now`, done, happening or to come |
| `Flow.handoff` | A link for another device: code for a camera, copy for a computer, open here |
| `Flow.qr` | The code alone |
| `Flow.problem` | Something that went wrong, with its way out |
| `Asking.cards` | A device or a machine waiting: what it is, from where, a device's digits (or a machine's key ending, in one quiet line), Allow and Not mine |
| `UI.Rail.rail_asking` | A device or a machine asking, as one row: the column's top, and over a phone's Home and places (`AskingLineLive`) |

## What the app's link carries

`loopyard://connect?url=…&key=…&name=…&page=…`. `page` is a page of the
same Loopyard to start at once connected; the app drops one on any other
address, and an app too old to know of it opens the front door instead.

- From Add a device, `page` is that page's own asking link, so the app's
  asking is tied to the page and its steps tick off.
- The app's address screen takes a pasted link, for one that arrived on a
  computer as plain text.

## Still open

- **Allowing when nobody is on Add a device.** Said at the column's top on
  every page, and over a phone's Home and places; a page deeper in on a
  phone (an agent, a sheet) still says nothing.
- **Browser access through the relay** (issue 2 in the relay repo).
- **The app's Switch link** (Remote access, in the app) is made for each
  view of that page and lasts ten minutes. It cannot be cancelled when the
  page closes: tapping it is what closes the page.
- **People from the command line.** `loopyard open` gets the owner in, and
  the People page does the rest. Adding or removing someone beside a
  running server needs a way to tell the server, which there is not yet.
- **A recovery kit** for being shut out away from the machine (a one-time
  code made on purpose, for the app only) was talked through and left: it
  is a standing secret, and nothing else here is. Revisit if it is missed.
- **Launch the app after installing it.** The page cannot follow someone
  to the App Store and back; universal links through loopyard.ai would.
- **Saved servers in the app**, kept in the keychain and synced (apps
  repo, issue 1).

## The way back in (2026-12-11)

`loopyard open`, on the server's machine, opens it in that machine's
browser signed in as the owner (on a new Loopyard, at the setup page). It
runs beside the server and proves itself by being run there. `loopyard
server link` prints the same link without opening it, with one for
another device. Started where it is already running, `loopyard` says where
it is, where its records are, and these commands. A Loopyard that was in
use before anyone signed in this way asks the owner for a name only.

Each device on a person's page says how it last reached the server:
through remote access, on this computer, on the network (with the
address) or over Tailscale.

## Shipped with it (2026-12-10)

- The app change (`page` in the connect link, a pasted link on the
  address screen) is on the apps repo's main, so it is a TestFlight build.
  An older app still works: it opens the front door and asks.
- The website docs say Add a device throughout: `add-a-device` (was
  `connect-a-phone`, which redirects), `people`, `another-browser`, `vpn`,
  `troubleshooting`, `security`, `remote-access`, with pictures of the
  pages as they are.

## A home restored from a backup

Who may get in is kept in the home (`people/`, `devices/`, `links/`).
Putting an older copy of it back puts back that day's answer: a device
signed out since is signed in again, and an invitation used since works
once more, until it runs out. Nothing in the home can tell it was
restored, so nothing warns. After a restore, look over People and Devices
and remove what should not be there; invitations run out a day after
they were made.
