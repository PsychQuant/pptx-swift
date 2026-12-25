import Foundation

/// PowerPoint 簡報結構
public struct Presentation {
    public var slides: [Slide]
    public var slideMasters: [SlideMaster]
    public var slideLayouts: [SlideLayout]
    public var theme: Theme?
    public var properties: PresentationProperties
    public var images: [MediaFile]
    public var slideSize: SlideSize
    /// 原樣保留的 part：投影片的原樣片段透過 relationship 引用、pptx-swift 不解讀
    /// 的內容（圖表、SmartArt 的各個 part、內嵌活頁簿……），以及它們再引用的 part
    /// （PsychQuant/pptx-swift#16）。由 `Slide.preservedRelationships` 與各 part 自己
    /// 的 `relationships` 以名稱引用；`PptxWriter` 只寫出仍被引用的那些。
    public var preservedParts: [PreservedPart]

    public init() {
        self.slides = []
        self.slideMasters = []
        self.slideLayouts = []
        self.theme = nil
        self.properties = PresentationProperties()
        self.images = []
        self.slideSize = SlideSize()
        self.preservedParts = []
    }

    // MARK: - Text Operations

    /// 取得整份簡報的純文字
    public func getText() -> String {
        slides.enumerated().map { index, slide in
            let slideText = slide.getText()
            return slideText.isEmpty ? "" : "--- Slide \(index + 1) ---\n\(slideText)"
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    /// 取得投影片數量
    public var slideCount: Int { slides.count }

    // MARK: - Slide Operations

    /// 新增投影片
    public mutating func addSlide(_ slide: Slide) {
        slides.append(slide)
    }

    /// 刪除投影片
    public mutating func deleteSlide(at index: Int) throws {
        guard index >= 0 && index < slides.count else {
            throw PPTXError.invalidIndex(index)
        }
        slides.remove(at: index)
    }

    /// 重新排列投影片
    public mutating func reorderSlide(from sourceIndex: Int, to destinationIndex: Int) throws {
        guard sourceIndex >= 0 && sourceIndex < slides.count else {
            throw PPTXError.invalidIndex(sourceIndex)
        }
        guard destinationIndex >= 0 && destinationIndex < slides.count else {
            throw PPTXError.invalidIndex(destinationIndex)
        }
        let slide = slides.remove(at: sourceIndex)
        slides.insert(slide, at: destinationIndex)
    }

    /// 複製投影片
    public mutating func duplicateSlide(at index: Int) throws -> Int {
        guard index >= 0 && index < slides.count else {
            throw PPTXError.invalidIndex(index)
        }
        let copy = slides[index]
        slides.insert(copy, at: index + 1)
        return index + 1
    }

    // MARK: - Media

    /// 取得圖片元素所嵌入的 media 檔：以 `Picture.mediaFileName` 精確比對 `MediaFile.fileName`
    /// （`ppt/media/` 下的直接檔名；讀檔時 `PptxReader` 只在 relationship 解析後確實落在
    /// `ppt/media/` 且該 part 存在時才設定 `mediaFileName`）。圖片未連結 media 或 media 不存在時回傳 nil
    public func mediaFile(for picture: Picture) -> MediaFile? {
        guard let name = picture.mediaFileName else { return nil }
        return images.first { $0.fileName == name }
    }

    /// `images` that a picture on a slide shows, group members included, or
    /// that a preserved relationship still in use points at (#16), in the
    /// order of `images`. `PptxWriter` writes only these: the rest belong to
    /// deleted slides or pictures, or to the source's own master and layouts,
    /// which it does not write.
    var imagesInUse: [MediaFile] {
        imagesInUse(preserved: PreservedContentPlan(self))
    }

    /// `imagesInUse` with the preserved content already worked out.
    func imagesInUse(preserved: PreservedContentPlan) -> [MediaFile] {
        func names(in elements: [SlideElement]) -> [String] {
            elements.flatMap { element -> [String] in
                switch element {
                case .picture(let picture): return [picture.mediaFileName].compactMap { $0 }
                case .group(let group): return names(in: group.elements)
                case .shape, .graphicFrame, .connector, .raw: return []
                }
            }
        }
        let used = Set(slides.flatMap { names(in: $0.elements) }).union(preserved.mediaFileNames)
        return images.filter { used.contains($0.fileName) }
    }

    // MARK: - Info

    public struct Info {
        public let slideCount: Int
        public let width: Int        // EMU
        public let height: Int       // EMU
        public let title: String?
        public let author: String?
    }

    public func getInfo() -> Info {
        Info(
            slideCount: slides.count,
            width: slideSize.width,
            height: slideSize.height,
            title: properties.title,
            author: properties.creator
        )
    }
}

// MARK: - Slide Size

/// 投影片尺寸（EMU 單位）
public struct SlideSize {
    public var width: Int    // cx，預設 10 inch = 9144000 EMU
    public var height: Int   // cy，預設 7.5 inch = 6858000 EMU

    public init(width: Int = 9144000, height: Int = 6858000) {
        self.width = width
        self.height = height
    }

    public var widthInches: Double { Double(width) / 914400.0 }
    public var heightInches: Double { Double(height) / 914400.0 }
    public var widthPoints: Double { Double(width) / 12700.0 }
    public var heightPoints: Double { Double(height) / 12700.0 }
}
