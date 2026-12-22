# Service mode units (opt-in)

The unit files that keep planwright's daemon running for one user: a systemd
user unit for Linux and a launchd agent for macOS. They are data. planwright
installs, enables and starts neither: put them where the rest of your machine's
configuration lives (a dotfiles repository, for one) and install them from
there.

What the daemon does, and what a host without it does instead, is in
[service mode](../../docs/core-rewrite/service-mode.md).

| File | Copy to |
| --- | --- |
| `planwright.service` | `~/.config/systemd/user/planwright.service` |
| `dev.planwright.service.plist` | `~/Library/LaunchAgents/dev.planwright.service.plist` |

## Before installing one

Enable service mode on the host, on your own approval record:

```sh
<plugin root>/libexec/planwright host enable service --approval <record> --commit <sha>
```

`<plugin root>` is the installed plugin's directory, whose launcher runs every
`planwright` command below too.

That records your yes and makes the link the units start from,
`core/current` in the plugin's data directory. It prints the install the link
names, which the units will start: check that it is the one you mean. The daemon
keeps the link on the installed version after an update. With no record the daemon refuses to run,
exiting 3.

The paths in both files are those of a plugin installed from the `planwright`
marketplace under `~/.claude`. For another marketplace or Claude directory,
change them to the data home `planwright doctor host` prints as its store,
less the final `/store`. In the launchd agent also replace each `/Users/YOU`,
since launchd expands no variable.

`PATH` must reach `claude`, `jq` and a shell. Add your version manager's shims
when they live elsewhere.

## Installing

On Linux:

```sh
systemctl --user daemon-reload
systemctl --user enable --now planwright.service
```

A user unit runs while you are logged in. `loginctl enable-linger` keeps it
running past that.

On macOS:

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/dev.planwright.service.plist
```

`planwright doctor host` then prints the daemon and each capability the host
has or lacks.

## Removing

Stop and remove the unit first (`systemctl --user disable --now
planwright.service`, or `launchctl bootout gui/$(id -u)/dev.planwright.service`),
then withdraw the yes with `planwright host disable service` on a record of its
own. In the other order the daemon stops itself at its next turn.
