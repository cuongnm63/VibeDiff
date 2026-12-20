import Foundation
import Testing
import VibeDiffTestSupport
@testable import VibeDiffCore

struct NodeVersionTests {
    private let home: TemporaryFolder
    private var environment: [String: String] { ["HOME": home.url.path, "PATH": "/usr/bin:/bin"] }
    private var project: URL { home.url.appendingPathComponent("project") }

    init() throws {
        home = try TemporaryFolder()
        for version in ["v18.20.4", "v22.3.0", "v22.22.0"] { try install(".nvm/versions/node/\(version)/bin") }
        try install("Library/Application Support/fnm/node-versions/v20.11.1/installation/bin")
        // Nothing in it.
        try FileManager.default.createDirectory(at: home.url.appendingPathComponent(".nvm/versions/node/v24.0.0/bin"), withIntermediateDirectories: true)
        for (name, text) in ["default": "lts/*", "lts/*": "lts/jod", "lts/jod": "v22.22.0", "loop": "loop2", "loop2": "loop"] { try write(".nvm/alias/" + name, text + "\n") }
    }

    private func write(_ path: String, _ text: String) throws {
        let url = home.url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func install(_ folder: String) throws {
        try write(folder + "/node", "")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.url.path + "/" + folder + "/node")
    }

    @Test func findsWhatIsInstalled() {
        let found = NodeInstallations(environment: environment)
        #expect(found.versions.map(\.name) == ["v22.22.0", "v22.3.0", "v20.11.1", "v18.20.4"])
        #expect(found.versions.map(\.source) == ["nvm", "nvm", "fnm", "nvm"])
        let applied = found.versions[0].applied(to: environment)
        #expect(applied["PATH"] == home.url.path + "/.nvm/versions/node/v22.22.0/bin:/usr/bin:/bin")
    }

    @Test(arguments: [("22", "v22.22.0"), ("v22.3", "v22.3.0"), ("v18.20.4", "v18.20.4"), ("node", "v22.22.0"), ("lts/*", "v22.22.0"), ("lts/jod", "v22.22.0"), ("default", "v22.22.0"),
                      ("2", nil), ("24", nil), ("22.9", nil), ("lts/none", nil), ("loop", nil), ("../alias/default", nil), ("", nil), ("22.3.0.1", nil)] as [(String, String?)])
    func understandsWhatAFileSays(text: String, name: String?) {
        #expect(NodeInstallations(environment: environment).version(text)?.name == name)
    }

    @Test func theNearestFileCounts() throws {
        #expect(NodeInstallations.request(in: "web/app", root: project) == nil)
        try write("project/.node-version", "18")
        try write("project/web/.nvmrc", "\n# the same as the server\n 22.3 # for now\n")
        #expect(NodeInstallations.request(in: "web/app", root: project)! == ("web/.nvmrc", "22.3"))
        #expect(NodeInstallations.request(in: "", root: project)! == (".node-version", "18"))
    }

    @Test func everyBranchKeepsItsChoice() throws {
        let found = NodeInstallations(environment: environment)
        var settings = NodeSettings()
        func use(_ branch: String?) -> NodeUse { found.use(NodeSettings(settings.stored), on: branch, in: "", root: project) }
        #expect(use("main") == .shell)
        settings.choose(.version("v20.11.1"), on: "main")
        // Another one begins with what was chosen last, until a file says more.
        #expect(use("main") == .version(found.versions[2], file: nil) && use("next") == use("main") && use(nil) == use("main"))
        try write("project/.nvmrc", "22.3")
        #expect(use("main") == .version(found.versions[2], file: nil) && use("next") == .version(found.versions[1], file: ".nvmrc"))
        settings.choose(.file, on: "main")
        #expect(use("main") == use("next"))
        settings.choose(.shell, on: "next")
        #expect(use("next") == .shell && use("main") != .shell)
        settings.chooseForAll(.version("v99.0.0"))
        #expect(use("main") == .missing("v99.0.0", file: nil) && use("next") == use("main"))
        settings.chooseForAll(.file)
        try write("project/.nvmrc", "24")
        #expect(use("main") == .missing("24", file: ".nvmrc"))
        try write("project/.nvmrc", "system")
        #expect(use("main") == .shell)
        // A branch with the name of one of the other settings.
        settings.choose(.shell, on: "all")
        #expect(settings.choice(on: "main", hasFile: true) == .file)
    }
}
