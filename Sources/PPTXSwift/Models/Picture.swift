import Foundation

/// 圖片元素（對應 p:pic）
public struct Picture {
    public var id: Int
    public var name: String
    public var description: String?
    public var position: Position
    public var size: Size
    /// 旋轉角度（`a:xfrm` 的 `rot`，ECMA-376 `ST_Angle`：以 60,000 分之一度為單位的
    /// 整數，順時針為正）。讀取時原樣保留；0（schema 預設）表示未旋轉，寫出時省略
    /// `rot` 屬性。正規化規則見 `PptxWriter`。
    public var rotation: Int
    /// 是否沿垂直軸水平翻轉（`a:xfrm` 的 `flipH`）。
    public var flipHorizontal: Bool
    /// 是否沿水平軸垂直翻轉（`a:xfrm` 的 `flipV`）。
    public var flipVertical: Bool
    /// 位置與大小是投影片自己寫的、從版面配置或母片繼承的，還是查不到。
    /// 程式建立的元素是 `.explicit`；位置、大小、旋轉或翻轉改成別的值之後也變成 `.explicit`。
    public var transformSource: TransformSource {
        transformAsRead?.source(ofCurrent: transform) ?? .explicit
    }
    /// 讀檔時沒有自己的 `a:xfrm` 才有值，見 `UnownedTransform`。
    var transformAsRead: UnownedTransform?
    var transform: Transform {
        Transform(position: position, size: size, rotation: rotation,
                  flipHorizontal: flipHorizontal, flipVertical: flipVertical)
    }
    public var imageRelationshipId: String    // r:embed 的值
    /// r:embed 所指 media part 的檔名（ppt/media/ 下，例 "image1.png"）；
    /// 讀檔時由投影片 relationships 解析，無法解析時為 nil
    public var mediaFileName: String?
    /// 外部連結圖片（`<a:blip r:link="...">`）所指的原始 Target（通常是 URL 或外部
    /// 檔案路徑）。讀檔時只在該 relationship 確實是 external（`TargetMode="External"`）
    /// 時才設定。`CT_Blip` 的 `r:embed`／`r:link` 是各自獨立的可選屬性（ECMA-376
    /// Part 1 §20.1.8.13），**可以同時出現**——PowerPoint「插入並連結」會同時留下
    /// 內嵌快取（`mediaFileName`）與指回原始檔案的連結（本欄位）；`PptxWriter` 兩者
    /// 都會寫出，不會因為有 `mediaFileName` 就丟掉本欄位（反之亦然）。
    public var externalImageTarget: String?
    /// `<a:srcRect>` of the picture's `blipFill` (crop); nil when absent.
    public var sourceRect: PictureSourceRect?
    /// `p:blipFill` 的填滿模式（`EG_FillModeProperties`：`<a:tile>`｜`<a:stretch>`）
    /// 的原樣 XML，self-contained（見 `RawSlideElement.xml`）。`nil` 表示預設的
    /// 「拉伸填滿整個框」，寫出 `<a:stretch><a:fillRect/></a:stretch>`，程式建出來的
    /// 圖片都是這個值。`PptxReader` 只在來源不是預設拉伸時才設定它：`<a:tile>`
    /// （並排，PsychQuant/pptx-swift#14），或 `fillRect` 帶內縮邊界的 `<a:stretch>`；
    /// `<a:stretch/>` 與 `<a:stretch><a:fillRect/></a:stretch>` 等價，都讀成 `nil`。
    /// 要把並排的圖片改回拉伸，設成 `nil`。
    public var fillModeXML: String?
    /// `p:spPr` 的 `EG_Geometry`：圖片的裁切形狀（圓形頭像是 `ellipse`，圓角截圖是
    /// `roundRect` 加調整值，自由裁切是 `<a:custGeom>`）。語意與
    /// `Shape.geometryDefinition` 完全相同；程式建出來的圖片是 `rect`
    /// （PsychQuant/pptx-swift#14：以前讀取時丟掉、寫出時一律 `rect`）。
    public var geometryDefinition: GeometryDefinition
    /// `geometryDefinition` 的型別化檢視，setter 語意與 `Shape.geometry` 相同。
    public var geometry: ShapeGeometry {
        get { geometryDefinition.typedView }
        set { geometryDefinition = geometryDefinition.replacingTypedView(with: newValue) }
    }
    /// 預設幾何的調整值；自訂路徑時為空陣列。唯讀。
    public var adjustments: [GeometryAdjustment] { geometryDefinition.adjustments }
    /// `p:spPr` 的填色（`EG_FillProperties`），語意與 `Shape.fill` 相同。這是圖片
    /// 「框」的底色（透明圖片底下看得到），不是圖片本身；圖片本身在 `p:blipFill`。
    public var fill: ShapeFill?
    /// 圖片外框（`<a:ln>`）。讀檔時保留原始 XML，見 `ShapeOutline`。
    public var outline: ShapeOutline?
    /// `p:style`（`CT_ShapeStyle`）的原始 XML，self-contained，與 `Shape.styleXML`
    /// 完全同一個機制與理由（PsychQuant/pptx-swift#11；#14 補上 `Picture`）。
    public var styleXML: String?
    /// `CT_ShapeProperties` 裡沒有 typed 對應的子元素（陰影、光暈等
    /// `<a:effectLst>`／`<a:effectDag>`，`<a:scene3d>`，`<a:sp3d>`，`<a:extLst>`），
    /// 原樣保存，與 `Shape` 的同名欄位完全同一個機制與理由
    /// （PsychQuant/pptx-swift#12；#14 補上 `Picture`）。原樣片段若引用
    /// relationship，它要在這張投影片的 `Slide.preservedRelationships` 裡才帶得走
    /// （#16）；帶不走時 `PptxWriter` 拒絕存檔，見 `Presentation.writeBlockers`。
    public var effectXML: String?
    public var scene3dXML: String?
    public var sp3dXML: String?
    public var extLstXML: String?
    /// `p:spPr` 的 `bwMode` 屬性，語意與 `Shape.blackWhiteMode` 相同。
    public var blackWhiteMode: String?

    public init(
        id: Int = 0,
        name: String = "",
        description: String? = nil,
        position: Position = Position(),
        size: Size = Size(),
        rotation: Int = 0,
        flipHorizontal: Bool = false,
        flipVertical: Bool = false,
        imageRelationshipId: String = "",
        mediaFileName: String? = nil,
        externalImageTarget: String? = nil,
        sourceRect: PictureSourceRect? = nil,
        fillModeXML: String? = nil,
        geometry: ShapeGeometry = .rect,
        adjustments: [GeometryAdjustment] = [],
        fill: ShapeFill? = nil,
        outline: ShapeOutline? = nil,
        styleXML: String? = nil,
        effectXML: String? = nil,
        scene3dXML: String? = nil,
        sp3dXML: String? = nil,
        extLstXML: String? = nil,
        blackWhiteMode: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.position = position
        self.size = size
        self.rotation = rotation
        self.flipHorizontal = flipHorizontal
        self.flipVertical = flipVertical
        self.imageRelationshipId = imageRelationshipId
        self.mediaFileName = mediaFileName
        self.externalImageTarget = externalImageTarget
        self.sourceRect = sourceRect
        self.fillModeXML = fillModeXML
        self.geometryDefinition = .preset(geometry.rawValue, adjustments: adjustments)
        self.fill = fill
        self.outline = outline
        self.styleXML = styleXML
        self.effectXML = effectXML
        self.scene3dXML = scene3dXML
        self.sp3dXML = sp3dXML
        self.extLstXML = extLstXML
        self.blackWhiteMode = blackWhiteMode
    }
}

/// The crop of a picture: its `blipFill`'s `<a:srcRect>` (ECMA-376 Part 1,
/// §20.1.8.55, `CT_RelativeRect`).
///
/// Each edge is how far that side of the image is moved inward, in
/// thousandths of a percent of the image's width (`left`, `right`) or height
/// (`top`, `bottom`): `100_000` is 100 %, `25_000` crops a quarter off that
/// side. A negative value moves the edge outward, adding empty space. The
/// visible part — what `a:stretch` fills the picture's frame with — is
/// `1 − (left + right) / 100_000` of the width and
/// `1 − (top + bottom) / 100_000` of the height.
public struct PictureSourceRect: Equatable {
    /// Scale of every edge: 100,000 = 100 %.
    public static let fullScale = 100_000

    public var left: Int
    public var top: Int
    public var right: Int
    public var bottom: Int

    public init(left: Int = 0, top: Int = 0, right: Int = 0, bottom: Int = 0) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    /// Whether every edge fits `xsd:int` (the transitional `ST_Percentage`
    /// the writer emits). `PptxWriter` refuses to write, and
    /// `NativeAspect` refuses to fit, a crop that does not: the reader could
    /// not read it back.
    public var isRepresentable: Bool {
        let range = Int(Int32.min)...Int(Int32.max)
        return [left, top, right, bottom].allSatisfy(range.contains)
    }

    /// Fraction of the image's width left visible (> 1 when extended).
    public var visibleWidthFraction: Double {
        1 - (Double(left) + Double(right)) / Double(Self.fullScale)
    }

    /// Fraction of the image's height left visible (> 1 when extended).
    public var visibleHeightFraction: Double {
        1 - (Double(top) + Double(bottom)) / Double(Self.fullScale)
    }
}
