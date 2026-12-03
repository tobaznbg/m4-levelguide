# m4-levelguide

World of Warcraft addon for **WoW Forever** by made four: a leveling navigator. The plan is made on the planner
website from your game state; the **m4-companion** app uploads the state and brings the plan back into the game.
The addon itself only shows the steps.

**Install:** use the [m4-companion app](https://github.com/tobaznbg/m4-companion) – it installs and updates this
addon. Do not download the source code.

## Use

- The current step sits at the top of the addon's quest list under the minimap ("Jetzt": what to do, distance,
  NPC portrait, quest, NPC, objectives, "Bewerten" and < >; the portrait can be switched off). The old floating step window comes back with the setting "Navi als
  eigenes schwebendes Fenster" (`/m4lg einstellungen`) or when the quest list is off
- `/m4lg guide` guide on / off, `/m4lg skip`, `/m4lg back`
- An accept / turn-in nearby while the current step is an accept or turn-in not done yet: said under it
  ("Dazu auch: ..."), the planned one stays the step
- World map: the current walk gold, later walks dotted silver
- several guides (level guides, dungeon pre-quest guides - the ones active on the website): pick one with the
  "Guide: ..." button in the step window or `/m4lg guides` (`/m4lg guides 2`); progress is kept per guide
- Steps tick off on their own: accepting, turning in, flights, hearthstone, learning flight points
- `/m4lg session` shows the state string (normally the companion picks it up after `/reload`)
- Flight points: the addon remembers every flight map you open and every newly discovered flight point at once; at
  login it reminds you to open the flight map once on a continent it has not seen yet
- Recorder: a new installation asks once how much it may record for better routes ("Ja (voll)" / "Nur das Nötigste");
  change it with `/m4lg rec full` or `/m4lg rec basic`. Never recorded: chat, other players, anything outside the game.

- The NPC of the next accept / turn-in step gets a quest symbol over his nameplate (`/m4lg plaketten` switches
  friendly NPC nameplates on); in his dialog the step's quests are highlighted green
- Collecting: the arrow leads to the nearest place not visited lately; the world map and the minimap show all places
  of the step (the next one gold); a place where an objective got finished is not offered again
- World map: a clock on the game's "?" of a finished quest the plan turns in later (the mouse shows the step and
  about when); handing it in anyway is fine, the guide ticks the step off
- The whole plan in the game: the minimap button (left click; right click: the step window on / off) or `/m4lg plan`
- "Bewerten" in the step window: rate the step's quest (fine / hard / group needed / bugged) - the planner learns
  from it; group needed / bugged quests are passed over at once
- In a dungeon the step window shows the run (XP, gold, time, per hour) and, after a loot roll, how each player
  rolled; runs are kept in the SavedVariables (`dungeonRuns`)
- Off the plan's way the window shows the way back (flight from - to); a step the player is already past on the way
  is left by itself
- Quests where an item has to be used: the step window says which, a button beside the window and a key use it;
  the mobs to use it on carry the item's icon on their nameplates

## Plan data the addon reads (for the planner)

Besides the fields in the companion's `addon/CONTRACT.md`:

- `plan.mobs2 = { npc, quest, kind, item, ... }` - **kind 3 = use an item on this mob** (e.g. 4726 "Broodling
  Essence": Draco-Incarcinatrix 900 on Black Broodling 7047). `item` = the item to use. The planner takes these from
  QuestieDB's `extraObjectives` / the quest's required source item; without them the mobs get no nameplate symbol.
  Kind 1 kill (`item` 0) and kind 2 loot (`item` = the drop) as before.
- step field `nid` (optional) - npc id of the step's NPC (`accept` / `turnin`), so the addon finds him without the
  English name matching the game's language.

## Development and releases

- Branch `dev` is development, `main` is live.
- A push to `main` starts the **Release** workflow; it waits for approval (environment `release`), then the release
  server signs the addon and every m4-companion app installs it. Raise `## Version:` in the toc for every release.
