import PlutoApp

if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--check-grammar" {
    PlutoApp.checkGrammar(CommandLine.arguments[2], CommandLine.arguments[3])
}
PlutoApp.run()
