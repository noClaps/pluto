import PlutoApp

let arguments = CommandLine.arguments
if arguments.count >= 4, arguments[1] == "--check-grammar" {
    PlutoApp.checkGrammar(arguments[2], arguments[3], inUse: arguments.count > 4 ? arguments[4] : nil)
}
if arguments.count == 4, arguments[1] == "--install-grammars" {
    PlutoApp.installGrammars(arguments[2], arguments[3])
}
PlutoApp.run()
