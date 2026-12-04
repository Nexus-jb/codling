# Testing Codling in the closed beta

Thank you for testing Codling. The closed beta is for finding what breaks on
devices and jailbreaks we do not have, before anyone else installs Codling.
Each run of the checks below, on your device, tells us more than any number
of runs on ours.

## Who can test

| You need | |
| --- | --- |
| A device | iPhone XS, iPhone XR or later, or an iPad with an A12 chip or newer |
| iOS | 15 or later |
| A jailbreak | Dopamine, rootless or RootHide |

Rootful jailbreaks are not supported. Burrow, the tweak loader that Safe Mode
needs, runs on both rootless and RootHide.

To apply, join the [Codling Beta Discord server](https://discord.gg/Q6cNndxacQ)
and post your device, iOS version and jailbreak in #apply. Accepted testers
get the Tester role, which opens #announcements, #reports and #chat.

## Installing

The address of the beta source is posted in #announcements. Add it in Sileo
or Zebra and install Codling from it: the source gives your device the build
for its jailbreak.

Keep Sileo or Zebra installed. Codling works beside them and removes neither,
so if something goes wrong, you still have a package manager you know.

To stop testing, remove Codling in Sileo or Zebra. Nothing else changes.

## The checks

Do them in order. A check you cannot do, such as one about paid packages
when you have not bought any, is left out. Note the result of each.

1. **Launch.** Open Codling. It opens on Featured.
2. **Device.** Open Device Info at the bottom of Featured. Your device, iOS
   version and jailbreak are right. Leave the UDID hidden.
3. **Refresh.** In Sources, tap the refresh button. Every source refreshes,
   or says plainly why it could not.
4. **Add a source.** Add a source with +, then remove it by swiping it.
5. **Security Check.** Open a signed source, such as Procursus or your
   jailbreak's own, and scroll to Security Check. It says the source is
   signed.
6. **Search.** Search for a package you know.
7. **Package page.** Open a package with a depiction. It shows inside
   Codling.
8. **Install.** Tap GET on a small free package, then Confirm on the queue
   bar and in the review. It says the changes were applied.
9. **Remove.** Tap REMOVE on that package and confirm. It is removed.
10. **Undo.** In the Queue tab, tap Undo Last Change and confirm. The package
    you removed comes back.
11. **Respring.** After a change has been applied, tap Restart SpringBoard
    under the result. SpringBoard restarts at once.
12. **Updates.** If updates are waiting, the Installed tab and Codling's icon
    show how many. Upgrade All installs them.
13. **Paid packages.** If you bought packages from a source with a payment
    provider, such as Havoc, Chariz or Nexus: sign in from the account
    button in Sources, then install one you own.
14. **Relaunch.** Close Codling from the app switcher and open it again. It
    opens at once.

On RootHide, checks 5, 9, 10 and 13 matter most: they cover what differs
there.

## Reporting

Open a [beta test report](https://github.com/Nexus-jb/codling/issues/new?template=beta-report.yml)
on GitHub, or post the same in #reports on Discord. Include:

- your device, iOS version and jailbreak;
- the Codling version, from Device Info;
- which checks passed, and for each one that did not, what you did and what
  you saw, with a screenshot.

When Codling closes by itself, it leaves a crash report. Find it in Settings,
Privacy & Security, Analytics & Improvements, Analytics Data, in the entries
that start with `Codling`, and attach it.

### Crashes for Safe Mode

Burrow's Safe Mode is experimental, and this beta is where we measure how
often the tweak it suspects is the one that caused a crash. If you use
Burrow's loader and the Burrow screen in Codling lists crashes, you can
help: open Crash Log, tap Share on a crash, and attach the file to a report,
with what you were doing and which tweak you think caused it, if you know.
Share only the crashes you choose to: the file holds the process, the
tweaks that were loaded, the crashed thread, and your device model and iOS
version, and nothing that identifies you.

Never post your UDID, passwords, sign-in codes or payment details. A
security problem goes to us privately, as [SECURITY.md](../SECURITY.md)
explains, not into a report.

## What this beta does not have yet

- Codling does not send crash reports anywhere. Share them yourself, as
  above.
