import OSMatesInterface
import SwiftUI

struct AboutCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About GON VM") { AboutPanel.show(name: "GON VM") }
        }
    }
}
