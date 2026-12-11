# Spirit Collector

Roblox creature-collection simulator. Code lives in `src/` and is synced into Roblox Studio with [Rojo](https://rojo.space).

## Setup

1. Install the tools pinned in `aftman.toml`: run `aftman install` in this folder.
2. In VS Code, start the Rojo server (`rojo serve`, or the Rojo extension), then connect from the Rojo plugin in Studio.
3. To test saving in Studio, publish the place and turn on **Game Settings > Security > Enable Studio Access to API Services**. Without it the game still runs, but data is temporary and a warning says so in the Output.

## Folder layout

```
blender/                 source .blend files (not synced to Roblox)
assets/                  exported models, textures, icons, audio (imported into Studio by hand)
src/
  ReplicatedStorage/
    Shared/Config/       tunable game data only, no logic
    Shared/Modules/      code shared by server and client (Types, Signal, Validate)
    Remotes/             the single list of every RemoteEvent / RemoteFunction
  ServerScriptService/
    Main.server.luau     the only server Script: starts every service
    Services/            server-authoritative gameplay (one ModuleScript per system)
  StarterPlayer/StarterPlayerScripts/
    Main.client.luau     the only LocalScript: starts every controller
    Controllers/         client UI, input and visual effects
  Workspace/             reserved; the map is built in Studio (see below)
```

## Rules the code follows

- **The server decides everything that matters.** Currency, inventory, rewards, capsule rolls and purchases are only ever changed by server services. The client sends requests ("use ability", "open capsule"); the server checks them and decides.
- **Every client-to-server remote goes through `RemoteGuard`**, which checks the exact argument count, a per-player rate limit and a validate function before the handler runs.
- **Remotes are created and looked up only through `Remotes`**, so a typo fails loudly.
- **Data changes only through `DataService:Set / Update / Increment`**, which also send the new value to that player's client.
- **One entry script per side.** New systems are ModuleScripts with `Init` (no yielding) and `Start` (may yield), added to the list in `Main`.

## The map and Rojo

`default.project.json` sets `$ignoreUnknownInstances: true` on Workspace, ReplicatedStorage, ServerScriptService and StarterPlayer. That means Rojo never deletes things you build or insert in Studio, such as the map or spirit models. Save the place file as usual: the map lives in the place, the code lives in this repo. Gameplay zones (field, sanctuary, capsule station) will be found by CollectionService tags that are documented in the step that adds them.

## Data

`ServerScriptService/Services/DataService` saves to the DataStore `PlayerData`, key `Player_<UserId>`, with:

- a session lock so two servers can never load the same player at once (prevents duplication on fast rejoins),
- autosave every 120 seconds, plus save on leave and on shutdown,
- a kick, never fresh data, when a live server can't load a player's save,
- automatic filling of new fields for existing players (`DataTemplate.luau`).

## Checks

```
rojo build default.project.json -o build.rbxlx   # project file is valid
stylua --check src                               # formatting
selene src                                       # lint (generate the Roblox std once with: selene generate-roblox-std)
```
