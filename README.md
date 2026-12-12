# A test source with an index apt cannot read

This branch is a flat APT source for testing Codling on a device. Its
`Packages` index has an entry with no `Package` field, as a source in the
wild had: apt stops for every source when it reads one. Codling leaves that
entry out of apt's copy of the index and says so on the source's page.

Add it in Codling as `https://raw.githubusercontent.com/Nexus-jb/codling/test/broken-index/`.
One package says it is a crack, so that Codling's security check finds it
when another app, such as Sileo, adds the source. Its packages have no
files: there is nothing to install. Remove the source after the test.
