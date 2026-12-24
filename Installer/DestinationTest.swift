// Evaluate the actual distribution script with a simulated Installer file API.
import Foundation
import JavaScriptCore

let xml = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let script = xml.components(separatedBy: "<![CDATA[")[1].components(separatedBy: "]]>")[0]
for (exists, info, expected) in [
    (false, "null", true),
    (true, "{CFBundleIdentifier:'local.audio.BridgeTwo'}", true),
    (true, "{CFBundleIdentifier:'local.audio.Bridge'}", false),
    (true, "null", false)
] {
    let context = JSContext()!
    context.evaluateScript("""
        var my = {result:{}}, system = {files:{
          fileExistsAtPath:function(path){
            if(path !== '/Applications/Bridge.app') throw Error('Wrong app path');
            return \(exists);
          },
          plistAtPath:function(path){
            if(path !== '/Applications/Bridge.app/Contents/Info.plist') throw Error('Wrong plist path');
            return \(info);
          }
        }};
        """ + script)
    precondition(context.exception == nil)
    let result = context.evaluateScript("checkDestination()")!
    precondition(context.exception == nil && result.isBoolean && result.toBool() == expected)
}
print("PASS • four simulated installer destinations")
