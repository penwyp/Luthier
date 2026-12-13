import KeyboardKit

extension OledAssetRepository {
    public static let dotMatrixBuiltIns: [OledAssetSummary] = animations.map { clip in
        .init(id: clip.id, name: clip.name, frameCount: clip.frames.count,
              durationMs: clip.frames.reduce(0) { $0 + $1.delayMs }, contentRevision: 1,
              width: 7, height: 7, assetKind: .pixelMatrix, frameDelays: clip.frames.map(\.delayMs))
    }

    static let dotMatrixFrames = Dictionary(uniqueKeysWithValues: animations.map { ($0.id, $0.frames) })

    private static let animations: [(id: String, name: String, frames: [OledFrame])] = [
        ("dot-smile", "微笑", [
            tile(620, ["..YYY..", ".Y...Y.", "Y.C.C.Y", "Y.....Y", "Y.P.P.Y", ".Y.P.Y.", "..YYY.."]),
            tile(180, ["..YYY..", ".Y...Y.", "Y.C.C.Y", "YP...PY", "Y.Y.Y.Y", ".Y.Y.Y.", "..YYY.."]),
            tile(130, ["..YYY..", ".Y...Y.", "Y.C..CY", "YP..CPY", "Y.Y.Y.Y", ".Y.Y.Y.", "..YYY.."]),
            tile(160, ["..YYY..", ".Y...Y.", "Y.C.C.Y", "YP...PY", "Y.Y.Y.Y", ".Y.Y.Y.", "..YYY.."])
        ]),
        ("dot-heart", "爱心跳动", [
            tile(130, [".PP.PP.", "PWWPPPP", "PWPPPPP", "RPPPPPR", ".RPPPR.", "..RPR..", "...R..."]),
            tile(140, [".......", "..P.P..", ".PWPPP.", ".RPPPR.", "..RPR..", "...R...", "......."]),
            tile(150, [".PP.PP.", "PWPPPPP", "PPPPPPP", "RPPPPPR", ".RPPPR.", "..RPR..", "...R..."]),
            tile(410, [".......", "..P.P..", ".PWPPP.", ".RPPPR.", "..RPR..", "...R...", "......."])
        ]),
        ("dot-bolt", "赛博闪电", [
            tile(160, ["...CC..", "..CC...", ".CC....", ".CCCCC.", "....C..", "...C...", "..C...."]),
            tile(80,  ["...WW..", "..WW...", ".WW...C", ".WWWWW.", "C...W..", "...W...", "..W...."]),
            tile(130, ["V...CC.", "...CC..", "..CC...", "..CCCC.", "....C..", "...C..V", "..C...."]),
            tile(370, ["...VV..", "..VV...", ".VV....", ".VVVVV.", "....V..", "...V...", "..V...."])
        ]),
        ("dot-star", "星星闪烁", [
            tile(190, ["...Y...", "...Y...", "..YWY..", "YYWWWYY", "..YWY..", "...Y...", "...Y..."]),
            tile(170, [".......", ".V.Y.V.", "..YYY..", ".YYWYY.", "..YYY..", ".V.Y.V.", "......."]),
            tile(220, ["C.....C", ".......", "...Y...", "..YWY..", "...Y...", ".......", "C.....C"]),
            tile(170, [".......", ".C.Y.C.", "..YYY..", ".YYWYY.", "..YYY..", ".C.Y.C.", "......."])
        ]),
        ("dot-music", "音符律动", [
            tile(160, ["....CC.", "..CCCC.", "..C..C.", "..C..C.", "..C.PP.", ".PP.PP.", ".PP...."]),
            tile(160, ["...CC..", ".CCCC..", ".C..C.V", ".C..C..", ".C.PP..", "PP.PP..", "PP....V"]),
            tile(160, ["....VV.", "..VVVV.", "..V..V.", "..V..V.", "..V.CC.", ".CC.CC.", ".CC...."]),
            tile(160, [".....VV", "...VVVV", "P..V..V", "...V..V", "...V.CC", "..CC.CC", "P.CC..."])
        ]),
        ("dot-cat", "小猫眨眼", [
            tile(720, ["C.....C", "CC...CC", "CPCCCCP", "C.Y.Y.C", "C..P..C", "C.W.W.C", ".CCCCC."]),
            tile(130, ["C.....C", "CC...CC", "CPCCCCP", "C.Y...C", "C..PYYC", "C.W.W.C", ".CCCCC."]),
            tile(110, ["C.....C", "CC...CC", "CPCCCCP", "C.....C", "CYYPYYC", "C.W.W.C", ".CCCCC."]),
            tile(210, ["C.....C", "CC...CC", "CPCCCCP", "C.Y.Y.C", "CP.P.PC", "C.W.W.C", ".CCCCC."])
        ])
    ]

    private static func tile(_ delay: Int, _ rows: [String]) -> OledFrame {
        let palette: [Character: RGB] = [
            "Y": RGB(255, 192, 36), "P": RGB(255, 71, 147), "R": RGB(215, 14, 67),
            "C": RGB(23, 230, 224), "V": RGB(134, 83, 250), "W": RGB(255, 246, 224)
        ]
        var pixels = [UInt8]()
        for row in rows {
            for symbol in row {
                let color = palette[symbol] ?? RGB(0, 0, 0)
                pixels += [color.red, color.green, color.blue, 255]
            }
        }
        return .init(rgba: pixels, delayMs: delay)
    }
}
