import PackagePlugin

/// Checks `languages.json` in every build and puts it into the app. A mistake in it stops the build.
@main struct EmbedLanguages: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        let list = context.package.directoryURL.appending(path: "languages.json")
        let out = context.pluginWorkDirectoryURL.appending(path: "LanguagesFile.swift")
        return [
            .buildCommand(
                displayName: "Checking languages.json", executable: try context.tool(named: "LanguageTool").url,
                arguments: ["embed", list.path, out.path], inputFiles: [list], outputFiles: [out])
        ]
    }
}
