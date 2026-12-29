# Replacement components

The Mac build does not run the original Windows program directly. SwARc statically
recompiles the game program for Apple silicon, and the platform services around it are
a mixture of runtime code and replacements written for this port.

This is a summary of the larger differences. It is not a promise that every legacy
Windows behaviour is reproduced exactly.

| Area | Replacement or difference |
| --- | --- |
| Graphics | DirectDraw 7 and Direct3D 7 are implemented over SDL and Metal. Some GDI calls are accepted without drawing. The window can be resized, and its green button takes the game into macOS's full screen: the picture is fitted into whatever size the window has and the game is told nothing of the size, so a larger window shows the same picture bigger, not at a higher resolution. |
| Sound | The QMixer interface is replaced and runs over the runtime mixer. Voice timing follows the host clock, so it is not sample-identical to the original. |
| Movies | Bink movies are played with an FFmpeg-based replacement. Some playback statistics reported to the game are simplified. |
| Clock and timers | Timing calls read the host’s steady clock. Sleep and thread timing therefore follow the Mac rather than a Windows machine. |
| Files | Game paths are matched case-insensitively on the Mac file system. The imported install is treated as read-only, with writable data kept separately. |
| Registry | Windows registry data is held by the runtime and saved in its own text format. |
| Input | DirectInput is mapped to the runtime implementation. Mac trackpad gestures and Control/Option-click are translated into the mouse input the game expects. Command stands for Control in the game's shortcuts, and Command-click holds the wheel button. Shift held with a slide of the pointer tilts and turns the camera as the wheel button does (in the original a slide with Shift down moves the hand). |
| Key and mouse names | On the Controls page and in hints the game's words for keys and mouse buttons are a Mac's (Command, Option, Delete, Return; Click, Right-Click, Scroll Up), unless the Settings app's "Key and mouse names" is set to the original's words. The game's pictures are not changed by this. |
| Control pictures | The small pictures beside a control are drawn for the pointing device in use (a mouse, a Magic Mouse or a trackpad; the Settings app's "Control pictures" chooses, and the game's own stay available). They were drawn for this port and are put in front of the game's own in a folder beside the game's files; the game's files are never changed. On the Fan Patch 1.42 build the Controls page also has a "Control Pictures" row under its list, whose arrows step through Automatic, Original game, Mouse, Magic Mouse and Trackpad: the pictures change at once, by the same step a start takes, and the choice is saved through the Settings app, so the two agree. The 1.00 build's Controls page is the game's own. |
| Menus | The Options screen has four rows the original does not (Sound, Master Volume, Screen, Resolution). The main menu has an Online tab that holds Start Skirmish Game and Join Online Game under a "Coming soon" heading, and Save / Load and Inside Temple buttons, shown once the Temple is built. Save / Load opens a page of the menu with the game's save slots (tabs Save, Load and Delete: a click on a slot saves or loads there, asking first when a save would replace a game and before a load; each saved game on the Save tab has a Rename button, which opens the game's own text box over the slot's name, and Delete asks first and moves the saved game into a Deleted Saves folder instead of erasing it), using the game's own save and load, so a save is the same set of files the Temple's Save Game room makes. Inside Temple takes the player into the Temple itself, and Escape leaves it as the game's own help says. |
| Start of a new game | A new game waits while a box, made from the game's own controls, asks how much of the beginning to play. "Skip the lessons" is this port's: a short run made from the script's own instructions replaces the start of the opening's script in memory, and the player's story file is not changed. The Fan Patch's three other answers are the skip that patch already has. |
| Copies of the saves | Before each start the app copies the profiles and saved games into a `Backups` folder when they have changed, and keeps the five newest copies. |
| Legacy services | Some old Windows, networking, joystick, MIDI, and setup services have no Mac equivalent here and return fixed or no-device answers. |
| Frame rate | Interactive runs are normally capped at 60 frames per second. The cap changes presentation rate, not the game’s turn rate. |
| Closing | Window close, Cmd-Q, and Dock Quit are passed to the game as a normal close request. If the game is in a sequence that ignores close requests, the app waits before ending the process. |

The replacement display, sound, movie, and timing code can behave differently from
the original Windows components even when the game simulation itself agrees.
