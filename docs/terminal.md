# Commands in a folder of their own

skymac's own Claude can run commands, with no window, in a fence that macOS holds (`sandbox-exec`). It is for working
something out or making something: a calculation, a conversion, a small script. It gets an empty folder and nothing else of
yours. Folders of yours and the internet are not part of this.

## The card

Claude asks with [consent](consent.md), and the card says "Run commands in an empty folder of its own, without the
internet", and under it "They can’t reach your files, your apps or the network." No Touch ID. One yes covers all commands of
the task, for at most 30 minutes, and ends like any other: **End**, **Stop**, Escape twice, a locked screen, sleep, another
user, the end of the conversation, quitting, or switching **Let it ask for more** off. A command that runs then ends at once.
A running command is also ended when you make a new request; the access itself stays for the conversation.

Only your own request to Claude gets this. A request from outside skymac, a task beside others, Apple's model and a model of
your own are not told of the tool, and are refused if they ask or call.

## What you see

The pill says "Running a command" while one runs. The pill and the Now page show "Extra access: 3 commands, 29 min" with
**End**. **Show Files** (a real click) opens the folder in Finder: it is on the Now page, and on the pill once it is opened.
There it is only while the access is open, and not while a command runs, since what a command makes is marked (below) when
it ends.

Later it is in Activity. An open row of a request whose commands ran has **Show Files** and "Files are kept until …", with
the day in your own date format, without unlocking the details. A request that ran commands under two yeses has two folders,
and a button and line for each one that is still there. The button is off, and the line says why, while a command runs in
that folder, while an ended access is still being marked, and, just after a start, until what an earlier one left is marked.
Past its time, until the daily look deletes it, it says "The files are deleted soon.", and once all of a request's folders
are gone "The files were deleted.", with no button. The entry remembers only the random id of each folder, which is looked up
directly in `Shell/` and never through a link. Removing an entry or **Clear Activity** leaves the files. A request from outside
skymac gets none of this.

Activity says how many commands ran and how each ended (exit code and time). The commands and what they printed, each cut to
2,000 characters and at most the last 40, are only in the sealed details. `actions.log` has the count, the code and the time,
and no command text or output. A command that is stopped with its request leaves its text in the sealed details, and its
output nowhere.

## The folder

`Shell/<id>` in skymac's support folder, readable by you alone, empty at first and the same for all commands of one yes. It
is kept for 7 days after its last use (looked at once a day, so it can stay up to a day longer), and **Delete All Data**
removes it. Removing it follows no link out of it.

What a command made is not trusted. After each command, and when the access ends, every file there gets macOS's quarantine
mark, so Gatekeeper asks before an app among them starts. `act` does not open anything in `Shell/`, by any spelling or
link, and no consent item covers it.

The mark comes when a command ends, not while it runs. A Finder window that you leave open on the folder shows what a later
command makes before it is marked. If skymac quits or crashes during a command, the files are marked at its next start.

## What the fence holds back

The profile starts from "deny all" (`Sources/SkymacControl/Fence.swift`) and allows:

- reading and writing the folder, and writing `/dev/null`;
- reading and running macOS itself (`/bin`, `/sbin`, `/usr` without `/usr/local`, `/System` without its data volume) and
  Apple's command line tools or the chosen Xcode's developer folder, and reading `/private/etc`;
- processes of its own, and signals to them.

So there is no reading, listing or asking about other files: what exists and what does not give the same refusal. No
network of any kind, also not to this Mac, and no sockets of other programs. No other apps, Apple Events, system services,
keychain, clipboard, preferences, devices or information about other processes. Setuid programs do not start, and no fence
can be put inside this one. The folder itself cannot be removed, renamed or replaced by a link. The command does not inherit
skymac's permissions.

Before the first command of each yes, skymac tries the fence with made-up files: reading and writing outside, a connection to
a listener of its own on this Mac and a signal to a process of its own must all be refused, and a plain command must work.
If something gets through, or the plain command does not work, nothing runs, the access to commands ends (the rest of what
you ticked stays) and the reply says so. If the check cannot be tried to the end, for time or memory, nothing runs and the
access stays. If `sandbox-exec` is missing or cannot apply the fence, the
command does not start.

The environment has only `PATH`, `HOME` and `TMPDIR` (both the folder), `LANG` and a mark for the clean-up. `git` and
`python3` are there if Apple's command line tools are. Nothing may wait for input.

## Limits

- Time: 60 s unless Claude asks for another, at most 300 s.
- Memory of all its processes together: 1 GB, 512 MB while macOS warns about memory, ended when that is critical.
- The folder: 2 GB, 200,000 files, or folders 1,000 deep. One file: 1 GB. Open files: 256. No core files.
- At most 64 processes. macOS also gets a limit for your whole user (what runs at the start of the command, and 128 more),
  so that a fork loop cannot take all the processes that you may have. Other programs of yours that start many processes
  during a command can make the command's own fail.
- Output: 15,000 characters each of stdout and stderr, the start and the end. Control characters are removed.

Memory and processes are looked at about five times a second, and the folder as often as measuring it allows, so a command
can go over for a while. The folder's size counts only files that have a name in it: one that a command removed and still
holds open takes space on the disk and is not counted, until the command ends.

## What is ended

When a command ends, however it ends, everything it started is ended too: its process group, those seen as its descendants,
those with its mark, those in a sandbox that stand in its folder (so a shell of yours there is left alone), and those that
macOS says are fenced with its folder and get no system services. That last one also finds
a process that left the group and dropped its mark. It was tried with such processes. Still, one that hides on purpose may
stay. It stays fenced in: it can do no more than the command could, and only in that folder. A later command of the same yes,
and the next start of skymac, end what they find.

## What was tried

On 28 December 2026, on one Mac with macOS 27.4, by the tests in `Tests/SkymacControlTests/FenceTests.swift`, which use the
real fence with made-up files: work in the folder; `git` and `python3`; reading, listing, asking about and writing outside;
a listing of the home folder (refused, nothing printed); symbolic and hard links out; a TCP and a Unix socket of the test;
a signal to a process of the test; setuid programs; a fence in the fence; `open` with a made-up app; processes that left
the group; time, output, folder size, file size, memory and number of processes; the limit on your user's processes (read, not
filled: no fork loop was run); a chain of folders too deep to measure; output and time with 3,000 files in the folder; the
quarantine mark; removal with links and a very deep tree. Consent, refusals and endings are tested with a pretended runner.

On 29 December the installed app ran two commands of a real Claude after one real card, with no second question, and **End** ended the access.

Not tried by hand in the installed app: **End** while a command runs, and **Show Files**, on the Now page or in Activity. Nor
Xcode's developer folder in place of the command line tools.

On 29 December, by hand with the same profile and a made-up file outside: reaching it by its number (`/.vol`) and through
`/System/Volumes/Data`, searching the disk for its name (`searchfs`), cloning, linking and moving it in or out, POSIX shared
memory, UDP to this Mac, looking up a web address, and renaming, marking or changing the rights of the folder itself. All were
refused. Without the fence, the same steps on the file, the search, shared memory and the network worked.

## What is not covered

- The fence is macOS's. A fault in it would be one in this too. `sandbox-exec` is marked deprecated by Apple.
- A command can read what every program on the Mac may read in `/System`, `/usr` and `/private/etc`, the number and kind
  of the processors and the version of macOS. `id` shows your user number and groups.
- What a command printed goes to Claude. It is marked as information and never instructions, which Claude may still misread.
- Claude can open the folder's files by other means that the card allows, such as pressing in Finder. Such steps are judged
  and asked about like any other, and the quarantine mark stays.
- What you open from the folder yourself is as safe as anything from the internet. A link in it can point anywhere.
- Compiling C or Swift is not promised.
