# omakvn

Native Omarchy bar integration for [`kvn`](https://github.com/yarikov/kvn), a terminal VPN client for Arch Linux.

![omakvn preview](preview.png)

`omakvn` brings everyday VPN controls to the Omarchy bar — connect and switch profiles, change routing, monitor traffic, and control the kill switch without opening the full TUI.

For VPN setup, profiles, routing, DNS, and other features, see the [`kvn` documentation](https://github.com/yarikov/kvn#readme).

## Installation

`kvn` must be installed first.

Install the full Omarchy integration with:

```bash
kvn setup --omarchy
```

This installs `omakvn` together with the Apps menu entry, Hyprland shortcuts, and floating-window rules.

To install only the bar plugin:

```bash
omarchy plugin add https://github.com/yarikov/omakvn.git --enable
```

## Update

```bash
omarchy plugin update yarikov.omakvn
```

When the installed `kvn` needs a newer `omakvn`, the panel says so and offers an **Update plugin** button, the first row of the panel, which runs the same command with `--yes`: it updates without showing the diff or asking for confirmation. `kvn doctor` and the `kvn` TUI point to it as well.

## Remove

```bash
omarchy plugin remove yarikov.omakvn
```

## Usage

* **Left click** — open the control panel
* **Right click** — connect or disconnect
* **Middle click** — open `kvn`

### Keybindings

| Key | Action |
|---|---|
| `j` / `k`, up/down | Move between controls |
| `gg` / `G` | Jump to the first or last control |
| `Enter` / `Space` | Activate the selected control |
| `h` / `l`, left/right | Change the routing mode |
| `s` | Disconnect |
| `r` | Reconnect |
| `Shift+A` | Toggle auto-connect |
| `Shift+K` | Toggle the kill switch |
| `t` | Open the full TUI |
| `Tab` / `Shift+Tab` | Switch between bar panels |
| `Escape` | Close the panel |

The panel can be used entirely with the keyboard or mouse.

Run the IPC tests with `sh tests/run` using an installed Quickshell.

### Before onboarding is finished

Until you finish the first-run tour in `kvn`, the widget changes nothing: the panel only asks you to finish onboarding and offers to open `kvn`. `Enter`, `Space` or `t` opens it, and a right click opens the panel instead of connecting.

## Credits

The original Omarchy integration was contributed by [Denis Chupritskiy](https://github.com/chupre).

## License

[MIT](LICENSE)
