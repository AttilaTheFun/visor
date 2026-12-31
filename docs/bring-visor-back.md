# Bringing Visor back over SSH

For when Visor on a Mac no longer answers and nobody sits at that Mac: the app didn't come back after an update, say. The
agents run under Visor, so none of them can do this for you.

Sign in over SSH **as the person Visor runs as**, not as root. That person must also be signed in at the Mac's own screen
(a locked screen is fine): Visor runs in that desktop session. After a restart of the Mac with nobody signed in,
sign in there first, by Screen Sharing if need be.

**Check this once, before you ever need it:** System Settings › General › Sharing › Remote Login › the ⓘ › "Allow full
disk access for remote users" is on. Without it, macOS may refuse step 3 with "Operation not permitted", and it can only be
turned on at the Mac's own screen.

## The short way, typed on a phone

If it went away during an update, give it ten minutes first: an update that fails puts the version before back by itself.
Then three lines, each short enough to type in a phone's SSH app:

```sh
curl -i localhost:7433/api/hello
/Applications/Visor.app/Contents/MacOS/Visor app-agent start
curl -i localhost:7433/api/hello
```

The first asks whether it's really down: `Failed to connect` is down, a line that begins with `HTTP/1.1` is up. The second
starts it. Wait 20 seconds before the third. If it's up now, go to "It's up again" at the end. If not, go on here, and paste
one block at a time, all in the same SSH session.

## 1. Look

```sh
V=/Applications/Visor.app
L=/Volumes/Visor/Logs; [ -d "$L" ] || L=~/Library/Logs
stat -f 'signed in at the screen: %Su' /dev/console
defaults read "$V/Contents/Info" CFBundleShortVersionString
pgrep -lx Visor || echo "Visor isn't running"
curl -s -m 5 -o /dev/null -w 'answer: %{http_code}\n' http://127.0.0.1:7433/api/hello
tail -n 20 "$L/visor-relaunch.log"
tail -n 40 "$L/Visor-server.log"
ls -t ~/Library/Logs/DiagnosticReports | grep '^Visor' | head -3
```

- **`answer: 000`** means that nothing answers. Any other number is an answer: Visor is up, and the fault is between it
  and your phone or Mac (the network or the VPN).
- **`visor-relaunch.log`** says how the last update or restart ended: `stayed up`, `was quit`, or that the version before was
  put back. **An update puts the version before back by itself** when the new one doesn't come up, which takes up to about
  five minutes, or ten when it never starts. Wait for that first.
- **`Visor-server.log`** ends with the last thing Visor said, and a file in `DiagnosticReports` is a crash.

## 2. Start it

```sh
"$V/Contents/MacOS/Visor" app-agent start
sleep 20; curl -s -m 5 -o /dev/null -w 'answer: %{http_code}\n' http://127.0.0.1:7433/api/hello
```

If it answers, you're done: the sessions carry on by themselves. (`401` is an answer: it only wants the password.)
`app-agent start` leaves a Visor that already runs as it is.

If it runs but doesn't answer, stop it, then start it again:

```sh
launchctl bootout gui/$(id -u)/com.LoganShire.Visor.app
n=0; while pgrep -qx Visor && [ $n -lt 60 ]; do sleep 1; n=$((n+1)); done
pgrep -lx Visor || echo "stopped"
```

`Boot-out failed: 3: No such process` only means that launchd wasn't running it. If Visor still runs after that minute, end
it with `pkill -9 -x Visor`. Do so only then: its containers' disks are left as after a power cut.

## 3. Put an older version back

Visor keeps no old version once a new one has stayed up for two minutes, so this one comes from its releases on GitHub.
Take the latest version that worked, and **no older one than you need**: an older Visor can lose settings that a newer
one added. Put its number in the first line.

```sh
OLD=0.115.1
V=/Applications/Visor.app
D=$(mktemp -d); cd "$D"
curl -fLO "https://github.com/AttilaTheFun/visor/releases/download/v$OLD/Visor-$OLD-macos.zip"
ditto -xk "Visor-$OLD-macos.zip" new
codesign --verify --deep --strict new/Visor.app && spctl --assess --type execute -v new/Visor.app
defaults read "$D/new/Visor.app/Contents/Info" CFBundleShortVersionString
```

Go on only if it says `accepted` and the version you asked for. Then stop Visor as in step 2, and:

```sh
mv "$V" "$D/replaced.app" && ditto new/Visor.app "$V"
"$V/Contents/MacOS/Visor" app-agent start
sleep 20; curl -s -m 5 -o /dev/null -w 'answer: %{http_code}\n' http://127.0.0.1:7433/api/hello
echo "the version replaced: $D/replaced.app"
```

- **If it answers,** delete the folder it names, and decline the update that failed when it's offered again.
- **Look at the log's end again** (step 1). If it says `is a later Visor's` and `Sessions are not being saved`, this version
  is too old for the data, though it answers: put a newer one in place. Never delete or move Visor's data to get past it.

## 4. If it still doesn't answer

- `ls -d /Volumes/Visor`: Visor's data may be on a volume of its own. If it's missing, `diskutil list` shows whether it's
  there but not mounted: `diskutil mount Visor`. Then step 2.
- `df -h /System/Volumes/Data /Volumes/Visor`: a full disk stops Visor too. Visor's volume can have a limit of its own, and be
  full while the disk isn't.
- Restart the Mac last. Someone then has to sign in at its screen before Visor starts.

## It's up again

1. `curl -i localhost:7433/api/hello` answers with a line that begins with `HTTP/1.1` (`401` is fine), and again two minutes
   later.
2. `pgrep -lx Visor` prints one line, with the same number both times. Another number means that it crashed and was started
   again: look at the log's end (step 1).
3. On your phone, Visor shows the Mac as connected, and the sessions are in the list. Those in a container may take a few
   minutes more.
4. Send a short message to one session. An answer means that all of it works.
