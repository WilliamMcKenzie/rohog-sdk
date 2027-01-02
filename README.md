# Rohog recorder

Rohog lets Roblox developers replay the last seconds before a player leaves their game. This is the part that goes into the game: one folder of Luau scripts.

> **Status: early.** Rohog is at [rohog.com](https://rohog.com).

## What it records

For each recorded player, until they leave:

- **The screen:** the game's own UI, and signs and labels in the world.
- **The world:** parts, models, terrain, lighting, effects and the camera.
- **Movement:** how characters and other things move. Every player is drawn as the same default character.
- **Input:** clicks, taps, cursor movement, and keys pressed outside text boxes.
- **Performance:** FPS, memory, freezes, and the recorder's own cost.
- **Errors:** errors in the game's scripts on the player's device, with script name, line and message.
- **The session:** the game's name, place ID and version, when it started, how long it lasted, whether it was a Studio test, how the player left, and touch or desktop.

Models and pictures the game uses are also sent, once each, so replays can show them.

It doesn't record sound, voice, or the chat window. Of Roblox's own menu it only saves when it was open and where the mouse or a tap was, so a replay can show how a player left.

**Who is recorded:** Rohog's server sets the share of players, and the game server picks when each one joins. In a Studio test everyone is recorded. Of a player who isn't picked, only these numbers are sent: how long they stayed, how they left, touch or desktop, average and lowest FPS, highest memory, and how many errors there were. Players who leave while the game is still loading are only counted, by how many seconds they stayed.

**Games with several servers or places:** a player who is teleported to another server didn't leave, so the first server makes no replay and no session for them. It only sends how long they were there. The server where they really leave reports them, and the time it gives starts when they arrived there. Someone who quits while a teleport is loading isn't counted.

**How much is sent:** the game server holds each recording in memory and sends it when the player leaves. It sends at least the last 15 seconds, and usually up to about 80, because a replay has to start from a full picture and those are made once a minute. The Rohog server sets the length. Average and lowest FPS, highest memory and the error count cover the whole session.

## What it hides

These are never put in a recording by the recorder:

- The player's user ID and avatar. Pictures of players are left out too.
- What someone types in a text box. Only asterisks are saved.

These are replaced or hidden in text:

- Names of players in the server become "You", "Player 2" and so on.
- Names on leaderboards become "Player 7" and so on, also for people who aren't in the server.
- Words in the game's own chat and name tags become "•••". Numbers stay.
- Words shaped like a username, such as `some_one` or `someone1234`, become "•••".

This works by recognizing names and labels, so **it can miss something**. In error messages, only names of players who are or were in the server are hidden. Watch a few replays of your own game before you rely on it.

To hide more, select any UI object in Studio and add a boolean attribute `RohogPrivate`, turned on. Words in it and everything inside it become "•••". Numbers and pictures stay.

## Add it to your game

You need a coding agent connected to Roblox Studio (MCP), and Python 3. Without them, see below.

1. Go to [rohog.com](https://rohog.com) and sign in with Roblox.
2. Choose **Add a game**, name it, and press **Get the prompt**.
3. Open your game in Studio, and give the prompt to your coding agent. It downloads this recorder and a short script, [add-rohog.py](https://rohog.com/add-rohog.py). The script adds one folder named `Rohog` to Workspace, in place of an older one, and turns on Allow HTTP Requests.
4. Press Play, play for about 20 seconds, and press Stop. The output says `[Rohog] Replay sent`, and your first replay shows up in Rohog.
5. Before you publish, check that both of these are on under **File > Experience Settings > Security**:
   - **Allow HTTP Requests**, so Rohog can send replays.
   - **Allow Mesh / Image APIs**, so it can read models and pictures.

The prompt has your game's key in it, and it's only shown once. The key can only add recordings to your game and can't read any. Still, keep it private: don't put the prompt, the filled-in recorder, or a place that contains it in a public repository or an uncopylocked game. If it gets out, get a new prompt in Rohog. That turns the old key off, so the recorder has to be added again.

### Without a coding agent or Python

The last `curl` command in the prompt downloads `Rohog.rbxmx` with your key filled in. Run it in a terminal, drag the file into the Studio window, turn on both settings above, and go on with step 4.

You can also build that file from this repository with Python 3. The key is in the prompt, after `Bearer`. This writes `Rohog.private.rbxmx`:

```sh
python3 sdk/build.py https://rohog.com YOUR_KEY
```

`Rohog.rbxmx` in this repository has no key, so it doesn't record. It's there to read or compare.

## Remove it

Delete the `Rohog` folder from Workspace and publish your game. Nothing else in your place was changed, apart from Allow HTTP Requests and Allow Mesh / Image APIs. Turn those off again if nothing else in your game needs them.

Servers that are already running keep recording until they close. Removing the recorder doesn't delete recordings that were already sent.

## Settings

Add these as attributes on the `Rohog` folder. All are optional.

| Attribute | Default | |
| --- | --- | --- |
| `RecordWorld` | `true` | parts, models and terrain |
| `RecordReshaped` | `true` | models your game reshapes while it runs, such as melting ice. Needs `RecordWorld` |
| `RecordLighting` | `true` | sun, sky, fog and lamps |
| `RecordEffects` | `true` | beams, trails, highlights and particles |
| `RecordUi` | `true` | the player's screen, and labels that float in the world |
| `RecordSigns` | `true` | signs on parts, when `RecordUi` is off |
| `RecordInput` | `true` | clicks, taps, keys and cursor |
| `RecordErrors` | `true` | error details. Errors are still counted when this is off |
| `RecordPlayers` | `true` | characters, and models with bones |
| `RecordDrawnPictures` | `false` | pictures your game draws with code. Leave this off if one could show a player's face or name |
| `WorldRate` | `3` | looks at moving things per second |
| `PlayerRate` | `10` | looks at characters per second |
| `WorldLimit` | `12000` | most parts to record |

Rohog's server can also make recording lighter or turn it off, for example if it turns out to slow a game down. It can't turn on anything you turned off here, and it can't change the recorder's code. To get a newer recorder, you add it again yourself.

To mark a moment of your own, from a LocalScript:

```lua
local Rohog = require(workspace:WaitForChild("Rohog"):WaitForChild("Api"))
Rohog.event("buy_failed", { item = "Kite" })
```

Event names keep their underscores. Names of players who are or were in the server are hidden in them. In text values, words shaped like a username are hidden too. Numbers are sent as they are, so don't put user IDs or other personal information in events.

## What it costs your game

- **Requests:** at most about 90 a minute per server, out of the 500 Roblox allows. About 60 are for recordings and 30 for new models and pictures. In a Studio test, models and pictures can take up to about 240 a minute. Settings and the numbers of players who aren't recorded add about one every few minutes.
- **Limits:** work that can wait stops when its time in a frame is up, and goes on in the next one. Long jobs are cut into pieces, and the longest piece in tests on a Mac took about 5 ms, when a large new model is read. What changes a lot, such as many moving parts, busy menus or models your game reshapes, is looked at less often when looking takes long on that device, and less again while the game runs below 55 FPS. Replays are then a bit less smooth. Not measured on a phone yet.
- **On phones:** on a Galaxy S10, in a game with about 500 models made by scripts, a recorded player got about 10 more short stutters in the first 25 seconds (50 instead of 40). For a player who wasn't recorded there was no measurable difference. This was measured with a slightly older version.
- **Memory on the server:** at most 8 MB per player. A longer recording is dropped.
- **If Rohog can't be reached** when a server starts, nobody is recorded. It tries again every two minutes, or not at all in Studio.

## The first replays can have gaps

In live games, players' devices send models slowly, a little at a time, so it doesn't get in the way of the game. Rohog keeps each model once it has it. So when a game is new to Rohog, its models arrive slowly at first, and **the first replays can miss some**. The same can happen after an update that adds many models.

In a Studio test, models are sent much faster, so a first replay from Studio can look more complete than the first ones from live servers.

## Recordings can be faked

The recording is made on the player's device, so someone who tampers with their game can send false data, including a wrong 3D shape for a part, which is then saved for your game's replays. The server script limits how much one player can send. Don't use recordings as proof against a player.

## Files

- `sdk/Recorder.server.luau` picks who is recorded, holds the recordings and sends them, and counts everyone else.
- `sdk/client/Start.luau` runs first on the player's device. For players who aren't recorded, it's the only part that runs.
- `sdk/Recorder.client.luau` and `sdk/client/` watch the game on the player's device. Hiding names is in `sdk/client/Common.luau`.
- `sdk/Rohog.luau` is the `Api` module for your own events.
- `sdk/build.py` packs it all into one file. Without an address and key it makes `Rohog.rbxmx`.

## License

[MIT](LICENSE)
