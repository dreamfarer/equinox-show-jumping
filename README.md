# Equinox: Homecoming Show Jumping

This client-side mod introduces show jumping for [Equinox: Homecoming](https://store.steampowered.com/app/3258290/Equinox_Homecoming/). Draw a course in a web-based course designer and ride it in the riding arena with faults for knockdowns, refusals, and riding over the time allowed.

https://github.com/user-attachments/assets/d5be6c52-f307-4c95-be8c-43c1477ff5a6

## Getting Started

> [!CAUTION]
> This mod runs code in an online game. Use it at your own risk. It doesn't read, change, or send any account or player data. Other players do not see your course or your results.

You need to own the game on [Steam](https://store.steampowered.com/app/3258290/Equinox_Homecoming/).

1. Download `equinox-show-jumping-v….zip` from the latest release ([here](https://github.com/dreamfarer/equinox-show-jumping/releases/latest)) and unzip it anywhere, for example, in `Downloads`.
2. Open the folder of the game: in Steam, right-click the game and choose **Manage**, then **Browse local files**.
3. Close the game and copy the `ThunderHorse` folder of the release into the folder of the game, so that it merges with the `ThunderHorse` folder that is there. If Windows shows the **Replace or Skip Files** dialog, choose **Replace the files in the destination**. This happens if you already have another mod that uses UE4SS installed.
4. Draw a course: open `editor/index.html` of the release in a browser and save the course to `ThunderHorse/Binaries/Win64/ue4ss/Mods/EquinoxShowJumping/courses` of the game.
5. Start the game, go to the race board next to the riding arena, and choose your course at **Show jumping**.
6. Ride through the start, jump the obstacles in the order of their numbers, and ride through the finish.

The mod works together with [Equinox: Homecoming First Person](https://github.com/dreamfarer/equinox-first-person). Both come with the same UE4SS, so install them in any order.

To remove the mod, delete `EquinoxShowJumping` from `ThunderHorse/Binaries/Win64/ue4ss/Mods`. To remove UE4SS as well, delete `dwmapi.dll` and `ue4ss` from `ThunderHorse/Binaries/Win64`.

## Help, Feedback, Issues, Suggestions

Have feedback, found a bug, have a feature request, or need help? Open an [issue](https://github.com/dreamfarer/equinox-show-jumping/issues/new/choose) on GitHub.

## Acknowledgements

This project wouldn't be possible without [Blue Scarab Entertainment](https://www.bluescarab.se/), the studio behind _Equinox: Homecoming_, and the people behind [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) modding API.

- **[LupinchenBrause](https://github.com/LupinchenBrause)**: Crafted the *Number 1* course.

## Disclaimer

This is an unofficial fan project. It is not affiliated with, endorsed by, or made with the permission of [Blue Scarab Entertainment](https://www.bluescarab.se/). _Equinox: Homecoming_ and everything in it belong to the studio. If you represent the studio and want this project taken down, open an [issue](https://github.com/dreamfarer/equinox-show-jumping/issues/new/choose) or contact me, and I will take it down.
