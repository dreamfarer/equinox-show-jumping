# Equinox: Homecoming Show Jumping

This client-side mod introduces show jumping for [Equinox: Homecoming](https://store.steampowered.com/app/3258290/Equinox_Homecoming/). Draw a course in a web-based course designer and ride it in the riding arena with faults for knockdowns, refusals, and riding over the time allowed.

> [!CAUTION]
> This mod runs code in an online game. Use it at your own risk. It doesn't read, change, or send any account or player data. Other players do not see your course or your results.

## Getting Started

You need the game on [Steam](https://store.steampowered.com/app/3258290/Equinox_Homecoming/).

1. Download `equinox-show-jumping-v….zip` from the latest [release](https://github.com/dreamfarer/equinox-show-jumping/releases/latest) and unzip it anywhere, for example, in `Downloads`.
2. Open the folder of the game: in Steam, right-click the game and choose **Manage**, then **Browse local files**.
3. Close the game and copy the `ThunderHorse` folder of the release into the folder of the game, so that it merges with the `ThunderHorse` folder that is there. If UE4SS is there already, its settings and its list of mods are replaced.
4. Draw a course: open `editor/index.html` of the release in a browser and save the course to `ThunderHorse/Binaries/Win64/ue4ss/Mods/EquinoxShowJumping/courses` of the game.
5. Start the game, go to the race board next to the riding arena, and choose your course at **Show jumping**.
6. Ride through the start, jump the obstacles in the order of their numbers, and ride through the finish. Leaving the arena ends the round.

To remove the mod, delete `EquinoxShowJumping` from `ThunderHorse/Binaries/Win64/ue4ss/Mods`. To remove UE4SS as well, delete `dwmapi.dll` and `ue4ss` from `ThunderHorse/Binaries/Win64`.

## Commands

Entered in the console of the game (`F7`). None is needed to ride a course.

| Command | |
| --- | --- |
| `esj corner` | Entered in each of the four corners of an arena: measures it and puts the course in its middle. |
| `esj anchor` | Puts the middle of the course where you stand, its top where you look. |
| `esj menu` | Opens the list of courses without the race board. |
| `esj reset` | Gives up the round. |
| `esj test` | Puts one obstacle in front of you, without a course. |
| `esj hud screen`, `world`, `off` | Where time and faults are shown. |
| `esj debug` | Says what the mod sees, also written to `UE4SS.log`. |

## Help, Feedback, Issues, Suggestions

Have feedback, found a bug, have a feature request, or need help? Open an [issue](https://github.com/dreamfarer/equinox-show-jumping/issues/new/choose) on GitHub.

## Acknowledgements

This project wouldn't be possible without [Blue Scarab Entertainment](https://www.bluescarab.se/), the studio behind _Equinox: Homecoming_, and the people behind [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS).