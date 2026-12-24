# Compile newer grammars on the user's Mac

Grammars and queries are built into Pluto, and newer ones can replace them without a rebuild. Pluto downloads their source at the versions Neovim's tree-sitter plugin pins, together with the queries written for those versions, and compiles them with the C compiler already on the Mac.

We considered having GitHub build them and downloading the result, which needs no compiler but adds a build to look after and binaries to trust. We also considered WebAssembly, which would contain a bad grammar but parses more slowly. Downloading and compiling one language takes two to five seconds.

## Consequences

A grammar is C code that runs inside Pluto, so the user is asked about each language's update, and each one is tried in a separate process before it is used. Pluto trusts the plugin's authors to pick good versions: the sources come over HTTPS from the repositories it names, but nothing publishes checksums for them.

Pluto looks for some parts of a file by the grammar's names for them. A new version that renames one is refused until Pluto is changed and rebuilt.
