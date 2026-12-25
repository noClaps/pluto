# Download and compile grammars on the user's Mac

Pluto comes with no grammars and no queries. `languages.json` names the source of each one at an exact commit. When a file first needs a language, Pluto asks, downloads its grammar and queries together, and compiles the grammar with the C compiler already on the Mac.

At first grammars were built into Pluto and only newer ones were downloaded. That meant two ways to get the same thing, copies of other projects' files in the repository, and a script that changed seven files to add a language. Now one file describes everything, and the way that updates work is the only way.

We considered having GitHub build them and downloading the result, which needs no compiler but adds a build to look after and binaries to trust. We also considered WebAssembly, which would contain a bad grammar but parses more slowly. Downloading and compiling one language takes a few seconds.

## Consequences

Until a language is downloaded, its files are plain text: no colours, folding, symbols or live Markdown. The first time needs a connection.

A grammar is C code that runs inside Pluto, so the user is asked about each language and about each update, and each one is tried in a separate process before it is used. The sources come over HTTPS from the repositories the file names, at the commits it names.

Once a day Pluto reads the newest `languages.json` from its own repository, so whoever can change that file decides which updates are offered. Every Monday a GitHub workflow brings the commits in it up to date and keeps what passes the tests.

Pluto looks for some parts of a file by the grammar's names for them. An update that renames one is refused, unless Pluto was built with that version.
