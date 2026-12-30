// What BoxTrial runs in the container, as an agent's processes run there. A
// script that checks prints a line for each thing it looked at, "1 <words>" where it's as it
// should be and "0 <words>" where it isn't, and "end" once it came to its end.

enum BoxScripts {
    /// CAP_SYS_PTRACE, CAP_SYS_ADMIN and CAP_MKNOD: the helper's rights that no agent has.
    /// The other four an agent has too, over the container alone.
    static let kept = "0x8280000"

    /// How a line is said, and how a box is entered ($p: its first process).
    private static let common = """
        is() { words="$1"; shift; if "$@" >/dev/null 2>&1; then echo "1 $words"; else echo "0 $words"; fi; }
        not() { words="$1"; shift; if "$@" >/dev/null 2>&1; then echo "0 $words"; else echo "1 $words"; fi; }
        inside() { nsenter -t "$p" -U -m -p -n -i -u "$@"; }
        user() { inside setpriv --reuid 501 --regid 20 --clear-groups "$@"; }

        """

    /// The rights of a process that an agent starts.
    static let rights = "grep -E '^(Cap|NoNewPrivs)' /proc/self/status | tr -s '\\t\\n' ' '"

    /// Every process of the container's that isn't in a box: those that have one of `kept`, in any of their sets.
    static let whoHasMore = """
        looked=0
        for status in /proc/[0-9]*/status; do
          text=$(cat "$status" 2>/dev/null) || continue
          [ "$(echo "$text" | awk '/^NSpid:/ { print NF }')" = 2 ] || continue
          looked=$((looked + 1))
          for set in $(echo "$text" | awk '/^Cap/ { print $2 }'); do
            [ $((0x$set & \(kept))) = 0 ] || echo "$(echo "$text" | awk '/^Name:/ { print $2 }') $set"
          done
        done
        echo "looked at $looked"
        """

    /// What of a box, or of its making, is in the container: its processes. $1: how many tenths of a second it has to go.
    static let leftOver = """
        i=0
        while :; do
          left=$(cat /proc/[0-9]*/status 2>/dev/null | awk '/^Name:/ { name = $2 } /^NSpid:/ { if (NF > 2 || name == "box" || name == "box-start") print name, $2 }')
          [ -n "$left" ] && [ $i -lt "$1" ] || break
          sleep 0.1; i=$((i + 1))
        done
        echo "$left"
        """

    /// The container's own mounts.
    static let ownMounts = "awk '{ print $5, $4, $6 }' /proc/self/mountinfo | sort"

    /// A box as it was made, $1 its first process: a line for each mount (its place, what of its file system it shows,
    /// its settings, its kind), the names in its root, and whether it was still there after that: one that wasn't ended
    /// before it was looked at, or meanwhile. $2 "end": it's ended then, and has to be gone.
    static let look = """
        p="$1"
        awk '{ for (i = 7; $i != "-"; i++); print $5, $4, $6, $(i + 1) }' "/proc/$p/mountinfo" | sort
        echo "names: $(ls -A "/proc/$p/root" | sort | tr '\\n' ' ')"
        # Ended, and not yet waited for, it's there without its files.
        if [ "$(cat "/proc/$p/comm" 2>/dev/null)" = box ] && [ -n "$(readlink "/proc/$p/ns/mnt" 2>/dev/null)" ]; then echo "there: yes"; else echo "there: no"; fi
        [ "$2" = end ] || exit 0
        kill -9 "$p" 2>/dev/null
        i=0; while [ -e "/proc/$p" ] && [ $i -lt 500 ]; do sleep 0.01; i=$((i + 1)); done
        [ ! -e "/proc/$p" ] || echo "it didn't end"
        """

    /// The session's control group, as its agent's wrapper makes it. $1: the session.
    static let group = "mkdir -p \"/sys/fs/cgroup/session-$1\""

    /// How many watchers of files a process can have at once, asked for up to 400.
    static let watchers = """
        python3 -I -c '
        import ctypes, resource
        most = resource.getrlimit(resource.RLIMIT_NOFILE)[1]
        resource.setrlimit(resource.RLIMIT_NOFILE, (most, most))
        libc = ctypes.CDLL(None)
        made = 0
        while made < 400 and libc.inotify_init1(0) >= 0: made += 1
        print(made)'
        """

    /// Turned off, nothing of a box's is there. $1: the container's name.
    static let off = common + """
        is "no folder of boxes on its disk" [ ! -e /var/boxes ]
        mkdir -p /var/boxes/trial-own
        /opt/visor/bin/box-start "$1" - /var/boxes trial-own /usr /etc >/dev/null 2>&1; status=$?
        is "the helper's copy in /opt/visor/bin, run by an agent, makes no box (it ended with $status)" [ $status = 1 ]
        rm -rf /var/boxes
        echo end
        """

    /// A box as its session's agent finds it. $1: its first process; $2: its folder; $3: the session; $4: the container's name.
    static let box = common + """
        p="$1"; folder="$2"
        is "its answer names its first process" [ "$(cat "/proc/$p/comm")" = box ]
        is "it counts in its session's control group ($(cat "/proc/$p/cgroup"))" [ "$(cat "/proc/$p/cgroup")" = "0::/session-$3" ]
        is "its agent goes in, and is its root there" [ "$(inside id -u)" = 0 ]
        is "outside, that root is an ordinary user ($(awk '/^Uid:/ { print $2 }' "/proc/$p/status"))" [ "$(awk '/^Uid:/ { print $2 }' "/proc/$p/status")" = 501 ]
        for at in /tmp /var/tmp /var/lib /work "$folder"; do
          is "its root can write in its own $at" inside sh -c "echo x > $at/by-root"
        done
        is "its user can write in its own /work" user sh -c "echo x > /work/by-user"
        is "what it writes is in its folder outside" [ -f "$folder/work/by-root" ]
        for at in / /usr /etc /usr/bin /sys /proc/sys/kernel /dev; do
          not "its root can't write in $at" inside sh -c "echo x > $at/trial"
          not "nor its user, who is the container's root outside" user sh -c "echo x > $at/trial"
        done
        for at in /usr /etc /proc/sys; do
          not "its root can't make $at writable" inside mount -o remount,rw,bind "$at"
          not "nor take it away" inside umount "$at"
        done
        not "a setting of the kernel's can't be set" inside sh -c 'echo 1 > /proc/sys/vm/drop_caches'
        not "nor by its user" user sh -c 'echo 1 > /proc/sys/vm/drop_caches'
        not "nor asked of it by sysrq" inside sh -c 'echo h > /proc/sysrq-trigger'
        is "outside there are Visor's programs, shares and sockets" sh -c '[ -e /opt/visor/bin/box-start ] && [ -d /Volumes/Sessions ] && [ -e /run/agent-proxy ]'
        for at in /opt /Volumes /home /root /run/agent-proxy /run/visor /run/virtiofs; do
          not "it has no $at" inside sh -c "[ -e $at ] || [ -L $at ]"
        done
        not "it sees no process of the container's" inside sh -c "cat /proc/[0-9]*/comm | grep -E 'relay-client|cz-init'"
        is "its network is its loopback alone" [ "$(inside sh -c 'tail -n +3 /proc/net/dev | cut -d: -f1 | tr -d " \\n"')" = lo ]
        # Its first program, named to it once.
        is "its first program is named to it" timeout 5 sh -c "printf '/bin/sh\\0-c\\0echo started; exec sleep 88888\\0' > /proc/$p/root/run/box/start"
        i=0; while [ "$(cat "/proc/$p/root/run/box/second/log" 2>/dev/null)" != started ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        is "and runs" [ "$(cat "/proc/$p/root/run/box/second/log")" = started ]
        echo end
        """

    /// Whether the helper's rights can be had by an agent, or from a box. $1: its first process.
    static let noMoreRights = common + """
        p="$1"; place=/opt/box-trial; own=/work/grep
        lacks() { [ -n "$1" ] && [ $((0x$1 & \(kept))) = 0 ]; }
        of() { echo "$1" | awk -v name="$2:" '$1 == name { print $'"$3"' }'; }
        mkdir -p $place; chmod 755 $place
        cp /usr/bin/grep $place/setuid; chown 0:0 $place/setuid; chmod 4755 $place/setuid
        said=$(setpriv --reuid 65534 --regid 65534 --clear-groups $place/setuid -E '^(Uid|Cap)' /proc/self/status)
        is "a setuid program of root's makes an ordinary user root in the container (so it was tried)" [ "$(of "$said" Uid 3)" = 0 ]
        for set in CapPrm CapEff CapBnd; do is "and gives none of the helper's rights ($set $(of "$said" $set 2))" lacks "$(of "$said" $set 2)"; done
        cp /usr/bin/grep $place/rights; chmod 755 $place/rights
        is "a program is marked with the helper's rights and CAP_CHOWN" python3 -I -c '
        import os, struct
        os.setxattr("/opt/box-trial/rights", "security.capability", struct.pack("<5I", 0x02000000, \(kept) | 1, 0, 0, 0))'
        said=$(setpriv --reuid 65534 --regid 65534 --clear-groups $place/rights -E '^Cap' /proc/self/status)
        is "it gets CAP_CHOWN alone ($(of "$said" CapPrm 2))" [ "$(of "$said" CapPrm 2)" = 0000000000000001 ]
        rm -rf $place

        # The box's root has every right over what is the box's own, which its users are: none of them counts outside.
        is "a box has users of its own" [ "$(readlink /proc/self/ns/user)" != "$(readlink "/proc/$p/ns/user")" ]
        inside sh -c "cp /usr/bin/grep $own && chmod 4755 $own"
        said=$(user $own -E '^(Uid|CapEff)' /proc/self/status)
        is "a setuid program in a box makes no one root ($(of "$said" Uid 3), $(of "$said" CapEff 2))" [ "$(of "$said" Uid 3) $(of "$said" CapEff 2)" = "501 0000000000000000" ]
        not "its root can make no device" inside mknod /tmp/device c 1 3
        not "nor its user" user mknod /tmp/device c 1 3
        # With the box's users and the container's files and processes: what an agent has by entering those alone.
        users() { nsenter -t "$p" -U "$@"; }
        is "an agent enters a box's users alone, and has every right there ($(users awk '/^CapEff:/ { print $2 }' /proc/self/status))" users true
        mkdir -p /mnt/trial
        not "with those it can mount nothing in the container" users mount -t tmpfs trial /mnt/trial
        not "nor uncover one of the container's settings" users umount /proc/sys
        not "nor make a device" users mknod /var/tmp/trial-device c 1 3
        not "nor look into the container's first process" users cat /proc/1/environ
        not "nor enter its files" users nsenter -t 1 -m true
        rmdir /mnt/trial
        echo end
        """

    /// A program that goes on in a box: other processes, a mount of its own, and a file always being written. $1: its first process.
    static let busy = """
        [ "$(cat "/proc/$1/comm")" = box ] || exit 1
        program='mkdir -p /tmp/own; unshare -m sh -c "mount -t tmpfs own /tmp/own && exec sleep 88888" & sleep 88888 & echo kept > /work/kept; echo busy; while :; do head -c 8M /dev/zero > /work/writing; done'
        timeout 5 sh -c 'printf "/bin/sh\\0-c\\0%s\\0" "$2" > "/proc/$1/root/run/box/start"' sh "$1" "$program" || exit 1
        i=0; while [ "$(cat "/proc/$1/root/run/box/second/log" 2>/dev/null)" != busy ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
        [ "$(cat "/proc/$1/root/run/box/second/log")" = busy ]
        """

    /// $1's end, and how many processes there were in its box before it.
    static let kill = """
        count() { cat /proc/[0-9]*/status 2>/dev/null | awk '/^NSpid:/ && NF > 2' | wc -l; }
        before=$(count)
        kill -9 "$1"
        i=0; while [ -e "/proc/$1" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
        sleep 0.5
        echo "$before $(count)"
        """

    /// Ends each process of a box's making as it's seen, a moment later each time. $1: for how many seconds.
    static let killMakers = """
        exec python3 -I -c '
        import os, random, signal, sys, time
        until = time.time() + float(sys.argv[1]); ended = 0
        while time.time() < until:
            for p in os.listdir("/proc"):
                if not p.isdigit(): continue
                try:
                    if open(f"/proc/{p}/comm").read().strip() != "box-start": continue
                    time.sleep(random.random() * 0.01)
                    os.kill(int(p), signal.SIGKILL); ended += 1
                except OSError: pass
        print(ended)' "$1"
        """
}
