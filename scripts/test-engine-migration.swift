import Foundation

// 引擎双内置插件化单测：校验规则、4 类升级迁移、单选互斥防全关、NovaAux.builtScheme 延迟重编、table 优先级。

func makeSuite() -> (UserDefaults, String) {
  let name = "im.nova.test.engine.\(UUID().uuidString)"
  let ud = UserDefaults(suiteName: name)!
  ud.removePersistentDomain(forName: name)
  return (ud, name)
}

func checkPlugin(_ manifest: String, files: [String: Data], folder: String? = nil) -> NovaPluginCheck {
  NovaPluginCheck(files: files, manifestText: manifest, folderName: folder, syllables: nil, base: nil)
}

func sealedManifest(id: String, type: String, extra: String = "", files: [String: Data]) -> String {
  var lines = [
    "id: \(id)",
    "type: \(type)",
    "name: 测试插件",
    "version: 1.0.0",
    "author: Nova",
    "license: GPL-3.0",
  ]
  if !extra.isEmpty { lines.append(extra) }
  lines.append("files:")
  for name in files.keys.sorted() {
    lines.append("  \(name): \(NovaPluginCheck.sha256(files[name]!))")
  }
  return lines.joined(separator: "\n") + "\n"
}

// MARK: 1. type: engine 与 type: phonoshape 校验及内置插件扫描

do {
  let psFiles = ["engine.tsv": Data("engine\tphonoshape\n".utf8), "README.md": Data("# PS\n".utf8)]
  let psCheck = checkPlugin(sealedManifest(id: "engine-phonoshape", type: "engine", files: psFiles),
                            files: psFiles, folder: "engine-phonoshape")
  precondition(psCheck.errors.isEmpty, "valid engine-phonoshape failed: \(psCheck.errors)")

  let clFiles = ["engine.tsv": Data("engine\tclassic\n".utf8)]
  let clCheck = checkPlugin(sealedManifest(id: "engine-classic", type: "engine", files: clFiles),
                            files: clFiles, folder: "engine-classic")
  precondition(clCheck.errors.isEmpty, "valid engine-classic failed: \(clCheck.errors)")

  // 非法 ID
  let badID = checkPlugin(sealedManifest(id: "engine-other", type: "engine", files: clFiles),
                          files: clFiles, folder: "engine-other")
  precondition(badID.errors.contains("输入引擎声明不符合 V1 规范"), "bad engine id should fail")

  // 内容与 ID 不匹配 / CRLF / 缺换行
  let mismatch = checkPlugin(sealedManifest(id: "engine-phonoshape", type: "engine", files: clFiles),
                             files: clFiles, folder: "engine-phonoshape")
  precondition(mismatch.errors.contains("输入引擎声明不符合 V1 规范"), "mismatched engine.tsv should fail")

  let crlfFiles = ["engine.tsv": Data("engine\tclassic\r\n".utf8)]
  let crlf = checkPlugin(sealedManifest(id: "engine-classic", type: "engine", files: crlfFiles),
                         files: crlfFiles, folder: "engine-classic")
  precondition(crlf.errors.contains("输入引擎声明不符合 V1 规范"), "CRLF engine.tsv should fail")

  // 禁止 settings
  let withSettings = checkPlugin(
    sealedManifest(id: "engine-classic", type: "engine",
                   extra: "settings:\n  flag: {type: bool, label: \"开关\", default: false}",
                   files: clFiles),
    files: clFiles, folder: "engine-classic")
  precondition(withSettings.errors.contains("输入引擎声明不符合 V1 规范"), "engine settings should fail")

  // 禁止额外文件
  var extraFiles = clFiles
  extraFiles["extra.txt"] = Data("x\n".utf8)
  let withExtra = checkPlugin(sealedManifest(id: "engine-classic", type: "engine", files: extraFiles),
                              files: extraFiles, folder: "engine-classic")
  precondition(withExtra.errors.contains("输入引擎声明不符合 V1 规范"), "engine extra file should fail")

  // 未知 type 错误枚举末尾包含 | engine
  let bogusType = checkPlugin(sealedManifest(id: "bogus", type: "unknown_type", files: clFiles),
                              files: clFiles, folder: "bogus")
  precondition(bogusType.errors.contains { $0.hasSuffix(" | engine") },
               "type error should end with ' | engine': \(bogusType.errors)")

  // 向后兼容：既有 type: phonoshape (smart-phonoshape) 校验规则保持不变
  let oldPS = ["phonoshape.tsv": Data("sp\tzrm\tflypy\tmspy\tsogou\naux\tzrm\tflypy\tmoqi\ndefault\tzrm\tzrm\n".utf8)]
  let oldPSCheck = checkPlugin(sealedManifest(id: "smart-phonoshape", type: "phonoshape", files: oldPS),
                               files: oldPS, folder: "smart-phonoshape")
  precondition(oldPSCheck.errors.isEmpty, "legacy phonoshape check should remain valid: \(oldPSCheck.errors)")

  // builtinOrder 与 defaultOn 约束
  precondition(NovaPlugins.builtinOrder.first == "zrm", "zrm must be first in builtinOrder")
  precondition(NovaPlugins.builtinOrder == ["zrm", "flypy", "mspy", "sogou", "aux-zrm", "aux-flypy", "aux-moqi", "engine-phonoshape", "engine-classic"],
               "builtinOrder mismatch: \(NovaPlugins.builtinOrder)")
  precondition(NovaPluginSwitches.defaultOn.contains("engine-phonoshape"), "defaultOn must contain engine-phonoshape")
  precondition(!NovaPluginSwitches.defaultOn.contains("engine-classic"), "defaultOn must not contain engine-classic")

  // 扫描仓库内真实内置插件目录（由脚本通过 argv[1] 传入）
  if CommandLine.arguments.count > 1 {
    let builtinURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let scanned = NovaPlugins.scan(builtin: builtinURL, user: nil)
    let ps = scanned.first { $0.id == "engine-phonoshape" }
    let cl = scanned.first { $0.id == "engine-classic" }
    precondition(ps != nil && ps!.usable && ps!.type == "engine" && ps!.typeName == "输入引擎",
                 "builtin engine-phonoshape scan failed: \(ps?.problems ?? ["missing"])")
    precondition(cl != nil && cl!.usable && cl!.type == "engine" && cl!.typeName == "输入引擎",
                 "builtin engine-classic scan failed: \(cl?.problems ?? ["missing"])")
    precondition(scanned.first?.id == "zrm", "zrm must sort first in scanned builtins")
  }
}

// MARK: 2. 四类用户一次性无损迁移（绝不删旧键）

// 2.1 全新安装：默认 engine-phonoshape（且先 migrateEngine 再 run 不误判为老用户）
do {
  let (ud, name) = makeSuite()
  defer { ud.removePersistentDomain(forName: name) }
  NovaPluginMigration.migrateEngine(ud)
  NovaPluginMigration.run(ud)
  let sw = NovaPluginSwitches(defaults: ud)
  precondition(ud.bool(forKey: NovaPluginMigration.engineKey), "fresh: engineKey must be set")
  precondition(sw.isEnabled(NovaEngine.phonoshape, builtin: true, type: "engine"), "fresh: phonoshape on")
  precondition(!sw.isEnabled(NovaEngine.classic, builtin: true, type: "engine"), "fresh: classic off")
  precondition(NovaEngine.active(in: ud) == NovaEngine.phonoshape, "fresh: active must be phonoshape")
}

// 2.2 存量老用户（多类历史键且 NovaPSActive == false）：保留 engine-classic，不删旧键
for (label, setup) in [
  ("NovaPluginsMigrated", { (ud: UserDefaults) in ud.set(true, forKey: NovaPluginMigration.doneKey) }),
  ("NovaLayoutChosen", { (ud: UserDefaults) in ud.set(true, forKey: "NovaLayoutChosen") }),
  ("NovaLayout", { (ud: UserDefaults) in ud.set("flypy", forKey: "NovaLayout") }),
  ("NovaAux", { (ud: UserDefaults) in ud.set("aux-moqi", forKey: "NovaAux") }),
  ("NovaOption.english", { (ud: UserDefaults) in ud.set(true, forKey: "NovaOption.english") }),
  ("NovaPSActive=false", { (ud: UserDefaults) in ud.set(false, forKey: "NovaPSActive") }),
] as [(String, (UserDefaults) -> Void)] {
  let (ud, name) = makeSuite()
  defer { ud.removePersistentDomain(forName: name) }
  setup(ud)
  NovaPluginMigration.migrateEngine(ud)
  let sw = NovaPluginSwitches(defaults: ud)
  precondition(sw.isEnabled(NovaEngine.classic, builtin: true, type: "engine"), "legacy(\(label)): classic on")
  precondition(!sw.isEnabled(NovaEngine.phonoshape, builtin: true, type: "engine"), "legacy(\(label)): phonoshape off")
  precondition(NovaEngine.active(in: ud) == NovaEngine.classic, "legacy(\(label)): active must be classic")
  precondition(ud.bool(forKey: NovaPluginMigration.engineKey), "legacy(\(label)): engineKey set")
}

// 2.3 旧 Beta 用户（NovaPSActive == true）：迁 engine-phonoshape，带出 NovaPSSp/NovaPSAux，保留旧键，记录 builtScheme
do {
  let (ud, name) = makeSuite()
  defer { ud.removePersistentDomain(forName: name) }
  ud.set(true, forKey: "NovaPSActive")
  ud.set("flypy", forKey: "NovaPSSp")
  ud.set("moqi", forKey: "NovaPSAux")
  ud.set("zrm", forKey: "NovaLayout")
  ud.set("aux-flypy", forKey: "NovaAux")
  ud.set("100-200", forKey: "NovaAuxStamp")
  NovaPluginMigration.migrateEngine(ud)
  let sw = NovaPluginSwitches(defaults: ud)
  precondition(sw.isEnabled(NovaEngine.phonoshape, builtin: true, type: "engine"), "beta: phonoshape on")
  precondition(!sw.isEnabled(NovaEngine.classic, builtin: true, type: "engine"), "beta: classic off")
  precondition(ud.string(forKey: "NovaLayout") == "flypy", "beta: NovaPSSp -> NovaLayout")
  precondition(ud.string(forKey: "NovaAux") == "aux-moqi", "beta: NovaPSAux -> NovaAux normalized")
  precondition(NovaAux.builtScheme(in: ud) == "aux-flypy", "beta: prior built aux preserved in NovaAuxBuiltScheme")
  // 旧键绝不删除（保降级兼容）
  precondition(ud.bool(forKey: "NovaPSActive") == true, "beta: NovaPSActive kept")
  precondition(ud.string(forKey: "NovaPSSp") == "flypy", "beta: NovaPSSp kept")
  precondition(ud.string(forKey: "NovaPSAux") == "moqi", "beta: NovaPSAux kept")
}

// 2.4 已迁移或已有显式引擎开关：跳过不覆盖
do {
  let (ud, name) = makeSuite()
  defer { ud.removePersistentDomain(forName: name) }
  ud.set(true, forKey: "NovaPSActive")
  ud.set("sogou", forKey: "NovaPSSp")
  ud.set("zrm", forKey: "NovaLayout")
  let sw = NovaPluginSwitches(defaults: ud)
  sw.set(NovaEngine.classic, true)
  sw.set(NovaEngine.phonoshape, false)
  NovaPluginMigration.migrateEngine(ud)
  precondition(NovaEngine.active(in: ud) == NovaEngine.classic, "explicit switch must not be overwritten")
  precondition(ud.string(forKey: "NovaLayout") == "zrm", "explicit switch must skip NovaPSSp copy")
  precondition(ud.bool(forKey: NovaPluginMigration.engineKey), "engineKey marked")

  // 幂等性：再次执行不变
  NovaPluginMigration.migrateEngine(ud)
  precondition(NovaEngine.active(in: ud) == NovaEngine.classic, "idempotent migration")
}

// MARK: 3. 单选互斥与永不全关不变量

do {
  let (ud, name) = makeSuite()
  defer { ud.removePersistentDomain(forName: name) }
  let sw = NovaPluginSwitches(defaults: ud)
  // 异常双关态仍必须回落为 1 套有效引擎（永不全关）
  sw.set(NovaEngine.phonoshape, false)
  sw.set(NovaEngine.classic, false)
  precondition(NovaEngine.active(in: ud) == NovaEngine.phonoshape, "never both off")

  // 仅 classic 显式开启
  sw.set(NovaEngine.classic, true)
  precondition(NovaEngine.active(in: ud) == NovaEngine.classic, "classic active when only classic on")

  // 切换回 phonoshape 并互斥关闭 classic
  sw.set(NovaEngine.classic, false)
  sw.set(NovaEngine.phonoshape, true)
  precondition(NovaEngine.active(in: ud) == NovaEngine.phonoshape, "mutex back to phonoshape")
  precondition(!sw.isEnabled(NovaEngine.classic, builtin: true, type: "engine"), "classic turned off")
}

// MARK: 4. NovaAux.builtScheme 与切回经典引擎延迟重编检测

do {
  let (ud, name) = makeSuite()
  defer { ud.removePersistentDomain(forName: name) }
  let baseStamp = "555-666"

  // 初始默认 aux-zrm：无需重编
  precondition(NovaAux.builtScheme(in: ud) == "aux-zrm", "default builtScheme is aux-zrm")
  precondition(!NovaAux.needsRebuild(in: ud, baseStamp: baseStamp), "default does not need rebuild")

  // 智能音形下即时切辅助码：记录旧 builtScheme=aux-zrm，不重编，切回 classic 时 needsRebuild == true
  NovaAux.selectWithoutBuild("aux-flypy", in: ud)
  precondition(ud.string(forKey: "NovaAux") == "aux-flypy", "instant aux switch saved")
  precondition(NovaAux.builtScheme(in: ud) == "aux-zrm", "builtScheme remains aux-zrm")
  precondition(NovaAux.needsRebuild(in: ud, baseStamp: baseStamp), "switching to classic detects mismatch")

  // 模拟 classic 编译完成
  ud.set("aux-flypy", forKey: NovaAux.builtSchemeKey)
  ud.set(baseStamp, forKey: "NovaAuxStamp")
  precondition(!NovaAux.needsRebuild(in: ud, baseStamp: baseStamp), "after build matches, no rebuild")
  precondition(NovaAux.needsRebuild(in: ud, baseStamp: "777-888"), "app upgrade baseStamp change triggers rebuild")

  // classic 已编 aux-flypy，切到 phonoshape 选回 aux-zrm，再切回 classic 必须触发清理回退
  NovaAux.selectWithoutBuild("aux-zrm", in: ud)
  precondition(NovaAux.builtScheme(in: ud) == "aux-flypy", "disk still has aux-flypy")
  precondition(NovaAux.needsRebuild(in: ud, baseStamp: baseStamp), "back to aux-zrm needs classic cleanup")

  // 存量老用户无 NovaAuxBuiltScheme 键、但有 NovaAuxStamp：推断 builtScheme == NovaAux
  let (ud2, name2) = makeSuite()
  defer { ud2.removePersistentDomain(forName: name2) }
  ud2.set("aux-moqi", forKey: "NovaAux")
  ud2.set(baseStamp, forKey: "NovaAuxStamp")
  precondition(NovaAux.builtScheme(in: ud2) == "aux-moqi", "legacy stamp infers builtScheme")
  precondition(!NovaAux.needsRebuild(in: ud2, baseStamp: baseStamp), "legacy built aux does not spurious rebuild")
}

// MARK: 5. table 方案优先于拼音引擎（四态边界）

do {
  func resolveLayoutType(engine: String, isTable: Bool) -> String {
    if isTable { return "table" }
    return engine == NovaEngine.phonoshape ? "phonoshape" : ""
  }
  precondition(resolveLayoutType(engine: NovaEngine.phonoshape, isTable: false) == "phonoshape", "ps + pinyin")
  precondition(resolveLayoutType(engine: NovaEngine.classic, isTable: false) == "", "classic + pinyin")
  precondition(resolveLayoutType(engine: NovaEngine.phonoshape, isTable: true) == "table", "ps + table => table priority")
  precondition(resolveLayoutType(engine: NovaEngine.classic, isTable: true) == "table", "classic + table => table")
}

// MARK: 6. candidate_column 能力与拒绝外部导入 type: engine

do {
  precondition(NovaPluginCheck.allowedCapabilities.contains("candidate_column"),
               "allowedCapabilities must contain candidate_column")
  let fm = FileManager.default
  let tmp = fm.temporaryDirectory.appendingPathComponent("test-engine-import-\(UUID().uuidString)", isDirectory: true)
  try! fm.createDirectory(at: tmp, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: tmp) }

  let builtins: [NovaPlugin] = {
    let builtinURL = CommandLine.arguments.count > 1
      ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
      : nil
    return NovaPlugins.scan(builtin: builtinURL, user: nil)
  }()

  for (id, tsv) in [
    ("engine-phonoshape", "engine\tphonoshape\n"),
    ("engine-classic", "engine\tclassic\n"),
    ("engine-custom", "engine\tcustom\n"),
  ] {
    let dir = tmp.appendingPathComponent(id, isDirectory: true)
    try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let files = ["engine.tsv": Data(tsv.utf8)]
    try! files["engine.tsv"]!.write(to: dir.appendingPathComponent("engine.tsv"))
    try! Data(sealedManifest(id: id, type: "engine", files: files).utf8)
      .write(to: dir.appendingPathComponent("manifest.yaml"))
    var rejected = false
    do {
      _ = try NovaPlugins.stageImport(from: dir, builtins: builtins, syllables: nil, base: { nil })
    } catch {
      rejected = error.localizedDescription.contains("当前版本暂不支持导入外部输入引擎插件")
    }
    precondition(rejected, "stageImport must reject external type: engine (\(id))")
  }
}

print("PASS test-engine-migration")
