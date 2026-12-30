<p align="center">
  <img src="Resources/PlayPin.png" width="128" height="128" alt="PlayPin app icon">
</p>

<p align="center">
  <img src="Screenshots/cards.png" width="367" height="385" alt="PlayPin in Cards mode with separate playback controls for Spotify and Brave">
</p>

<p align="center">
  <a href="https://buymeacoffee.com/egesafak"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" width="132" alt="Buy me a coffee"></a>
</p>

# PlayPin

PlayPin keeps playback controls in your Mac’s menu bar, even when the music stops.

macOS 27.3 replaced the Now Playing menu bar item with a Live Activity that disappears five seconds after playback is paused. I built PlayPin as a lightweight alternative.

**Click** the play circle to open the controls, **right-click** to play or pause. Turn off **Show Menu on Click** to swap those actions.

**Middle-click** the play circle to toggle playback with either setting.

While the controls are open, press **Space** to play or pause, **←** or **→** to seek five seconds back or forward. **Middle-click** a card to play or pause that source.

In **Cards** mode, drag anywhere on the seekbar to scrub from the current playback time. A click alone does nothing. To jump to the clicked time instead, turn off **Drag to Scrub** in the gear menu. PlayPin remembers your choice.

Click the time on the right to switch between remaining and total time. PlayPin remembers this choice for each app across launches. New apps start with remaining time.

## Installation

PlayPin requires macOS 14 or later. [Download the latest release](https://github.com/Ege-Safak/PlayPin/releases/latest) for Apple silicon Macs. The prebuilt app is signed and notarized.

To build from source, install Xcode with Swift 6 and run `./build.sh` from the project folder.

Move `PlayPin.app` to **Applications** and open it.

PlayPin has no Dock icon. Choose **Open at Login** if you want it to start with your Mac.

## Resource use

The PlayPin 0.5 release is a **1.1 MB download**.

PlayPin listens for playback changes while the menu is open. During playback, the seekbar refreshes four times per second. Closing the menu stops the playback helper.

| Menu state | CPU (% of one core) | Memory |
| --- | ---: | ---: |
| Closed after launch | <0.01% | 13.1 MB |
| Cards open during playback (one player with artwork) | 0.95% | 29.3 MB |

After 10 open-and-close cycles, memory settled at **24.3 MB** with the menu closed.

Measured on an M4 Mac running macOS 27.3.1. Figures include PlayPin and its playback helper. Memory is the combined physical footprint. The idle sample lasted 35 seconds. Playback and repeated-opening figures are medians of three runs, with about 12 seconds of playback measured per run.

## Playback and permissions

PlayPin uses Apple’s private MediaRemote framework to read and control playback.

When another player is active, macOS may ask for **Automation** permission so PlayPin can control the selected player directly.

## Development

Run `./test.sh` to test PlayPin. After building, run `./test.sh --menu --live --routing` for the full test suite.

## Support

If you enjoy using PlayPin, you can [buy me a coffee](https://buymeacoffee.com/egesafak).

## License

PlayPin is licensed under the [GNU General Public License v3.0](LICENSE) (`GPL-3.0-only`).

PlayPin uses a modified version of [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter), licensed under the [BSD 3-Clause license](Bridge/LICENSE).
