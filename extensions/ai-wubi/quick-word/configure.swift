import Foundation
let domain = "pbs" as CFString
let key = "NSServicesStatus" as CFString
let name = "org.novaaiwubi.word-service - Nova 五笔造词 - addWubiWord"
var services = CFPreferencesCopyAppValue(key,domain) as? [String:Any] ?? [:]
var settings = services[name] as? [String:Any] ?? [:]
if settings["key_equivalent"] == nil { settings["key_equivalent"] = "^~w" }
settings["enabled_context_menu"] = true
settings["enabled_services_menu"] = true
services[name] = settings
CFPreferencesSetAppValue(key,services as CFPropertyList,domain)
exit(CFPreferencesAppSynchronize(domain) ? 0 : 1)
