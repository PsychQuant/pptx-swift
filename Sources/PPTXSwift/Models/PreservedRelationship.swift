import Foundation

/// 一個原樣保留的 relationship：來源 part（投影片，或另一個保留的 part）的 rels 裡
/// 的一筆，**Id 與來源相同**（PsychQuant/pptx-swift#16）。
///
/// 原樣保留的 XML 片段（`RawSlideElement.xml`、`ShapeFill.raw`、`TableCell.tcPrXML`
/// ……）裡的 `r:embed="rId5"` 寫出時一個字都不改，所以它引用的 relationship 必須
/// 以同一個 Id 出現在寫出的 rels 裡。`PptxWriter` 把投影片的
/// `Slide.preservedRelationships` 中「還有片段引用」的那幾筆照 Id 寫回，自己配置的
/// relationship（版面配置、typed 圖片、備忘稿頁）改用不與它們相同的 Id。
///
/// 不採「重新配號並改寫片段」的原因：片段保持逐字不變就不可能改壞；而且 SmartArt
/// 的資料 part 以 `<dsp:dataModelExt relId="rId6">` 指名投影片的 drawing
/// relationship，那個屬性不在 relationships 命名空間、也不在投影片裡，重新配號會
/// 讓它懸空。
public struct PreservedRelationship: Equatable {
    /// 來源 part 的 rels 裡寫的 `Id`，原樣。
    public var id: String
    /// `Type` 的 URI，原樣。
    public var type: String
    public var target: Target

    public enum Target: Equatable {
        /// `TargetMode="External"`：`Target` 原樣（超連結的網址、連結圖片或連結
        /// 活頁簿的路徑）。
        case external(String)
        /// `ppt/media/` 裡的檔案：`Presentation.images` 中 `MediaFile.fileName` 與
        /// 它相同的那一個。寫出的 part 名稱由 writer 決定（通常就是原檔名）。
        case media(fileName: String)
        /// 套件裡的另一個 part：`Presentation.preservedParts` 中 `PreservedPart.name`
        /// 與它相同的那一個。
        case part(name: String)
    }

    public init(id: String, type: String, target: Target) {
        self.id = id
        self.type = type
        self.target = target
    }
}

/// 一個原樣保留的 part：pptx-swift 不解讀它的內容，位元組、content type 與它自己的
/// relationship 都照來源寫回（PsychQuant/pptx-swift#16）。圖表（`ppt/charts/`）、
/// SmartArt（`ppt/diagrams/`）、內嵌的活頁簿或 OLE 物件（`ppt/embeddings/`）等，
/// 都是投影片的原樣片段透過 relationship 引用的內容。
///
/// `PptxWriter` 只寫出「還被引用」的 part：從各投影片仍有片段引用的
/// `Slide.preservedRelationships` 出發，沿著 `relationships` 走得到的那些。刪掉圖表
/// 之後，它的 part 留在 `Presentation.preservedParts` 裡也不會寫進檔案。
public struct PreservedPart: Equatable {
    /// 套件裡的 part 名稱，不含開頭的斜線，例如 `ppt/charts/chart1.xml`。寫出時用
    /// 同一個名稱。不能是 pptx-swift 自己會寫的 part（投影片、版面配置、母片、
    /// 備忘稿、`ppt/media/`、`docProps/`、`ppt/presentation.xml`……），也不能含
    /// `..`、`_rels` 等路徑片段——那樣的名稱會讓 `PptxWriter` 拒絕存檔，見
    /// `Presentation.writeBlockers`。
    public var name: String
    public var data: Data
    /// 來源套件的 `[Content_Types].xml` 為這個 part 宣告的 content type（`Override`
    /// 或副檔名的 `Default`）。`nil` 時 writer 對 `.xml` 寫 `application/xml`，
    /// 其餘寫 `application/octet-stream`。
    public var contentType: String?
    /// 這個 part 自己的 relationship，Id 與來源相同：part 的內容原樣寫回，裡面的
    /// `r:id` 等引用靠這些 Id 才找得到目標。
    public var relationships: [PreservedRelationship]

    public init(name: String, data: Data, contentType: String? = nil, relationships: [PreservedRelationship] = []) {
        self.name = name
        self.data = data
        self.contentType = contentType
        self.relationships = relationships
    }
}
