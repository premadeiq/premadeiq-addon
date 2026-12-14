# PremadeIQ

An addon that records **Epic Battleground** statistics in World of Warcraft
(Midnight 12.1, `## Interface: 120105, 120107`) and lets you contribute to a
shared community table.

## In the battle

- **Win chances** for the current Epic BG, read from both teams on the
  scoreboard: past win rates and the average honor level of known players.
- **Organized-group notice**: a short, informational notice when a known
  organized group is on the enemy team, based on community-contributed data.
  A leader with one group of friends is normal play; the notice is about
  several groups stacked on one side. Several groups stacked with no known
  leader show as "possible premade".
- **Participants panel**: which players in the battle belong to those groups,
  plus guilds you chose to watch.
- **My lists**: your own named player lists with a colour and a note per
  player; listed players in the battle show in their own window. Optionally
  kept in your account (Uploader 0.9.21+), visible only to you.
- On login the chat says whether the community list is loaded.

## After the battle

- Records the post-match scoreboard of every Epic BG (kills, damage, healing)
  and the base/objective ownership timeline (Alterac Valley, Isle of Conquest,
  Ashran, Wintergrasp, Slayer's Rise).
- Regular, rated and Blitz battlegrounds are recorded too and kept separately.
- Notes when each player appeared on the scoreboard and dropped off it, so the
  site can show who left early.
- A `/reload` mid-battle does not lose the match.
- Six languages: English, Russian, German, French, Spanish, Italian.

The addon **never sends anything out by itself** — it only writes statistics to
your local `SavedVariables`. To share them with the community and see the table
on the website, you install a separate app — **PremadeIQ Uploader** (optional;
Windows, also in the Microsoft Store, macOS and Linux).

## Installation

### CurseForge / Wago (recommended)
1. Install an addon manager (CurseForge App, WowUp, …).
2. Search for **PremadeIQ** and click Install.

### Manual install
1. Download the zip from [GitHub Releases](https://github.com/premadeiq/premadeiq-addon/releases).
2. Extract it into `World of Warcraft\_retail_\Interface\AddOns\`.
3. You should end up with an `AddOns\PremadeIQ\` folder.

## Sharing data with the community

The addon ships with an empty list of known organized groups, and it cannot
fetch anything by itself — that list is community-contributed data, and it
arrives with the Uploader. Without it the notice feature has nothing to match
against and stays quiet.

1. Install **PremadeIQ Uploader** — a separate app that reads your
   `SavedVariables` and sends the statistics to the PremadeIQ server.
   [Install guide](https://premade.online/install)
2. Sign in with Discord (any Discord account — you don't have to join a
   server), play one Epic BG, and type `/reload` or log out so the game
   writes the match to disk.
3. One finished Epic BG a week keeps your access open. Free.
4. Five finished Epic BGs a week open the whole site: player search,
   match breakdowns, enemy leaders. Free, no paid tier.

Don't want to share? Just don't install the Uploader — the addon stays purely
local.

## Commands

| Command | Action |
|---------|--------|
| `/piq status` | players, samples and matches in your local database, age of the community list |
| `/piq uploader` | link to download the Uploader and the Discord |
| `/piq snapshot` | manual snapshot (in a BG only) |
| `/piq premade` | check the current enemy team against community data |
| `/piq odds` (or `/piq forecast`) | win chances for the current match (Epic BG only) |
| `/piq lists` | open the list manager |
| `/piq copy` | copy the last notice for chat |
| `/piq options` (or `config`, `settings`) | open the options panel |
| `/piq debug on\|off` | debug mode |
| `/piq reset confirm` | wipe the local database |
| `/piq version` | addon version |

## Privacy

- Statistics are stored locally in
  `WTF/Account/<ACCOUNT>/SavedVariables/PremadeIQ.lua`.
- The addon **sends nothing out by itself**. Data only reaches the PremadeIQ
  server if you separately install the **Uploader**.
- To delete your data from the server: ask in Discord `#support` (or `POST
  /api/me/delete`).

## Version

The version lives in `PremadeIQ.toc` (`## Version:`) — the single source of
truth. Changelog: [CHANGELOG.en.md](CHANGELOG.en.md)

## Support

- Discord: the [EPIC](https://discord.gg/KGPKRWt4MG) server
- GitHub Issues: https://github.com/premadeiq/premadeiq-addon/issues
