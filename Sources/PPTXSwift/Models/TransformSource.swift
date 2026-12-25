/// 形狀或圖片的位置與大小（`a:xfrm`）從哪裡來。
///
/// 佔位框（`p:ph`）可以不寫自己的 `a:xfrm`，位置由版面配置、再由母片決定；
/// 只看投影片的 XML 會把這種框讀成 0,0,0,0。`PptxReader` 改為往上查出實際的
/// 位置，並用這個值記下它是查來的，不是投影片自己寫的。
public enum TransformSource: Equatable, Sendable {
    /// 投影片自己有 `a:xfrm`，或元素是由程式建立的。
    case explicit
    /// 投影片沒有 `a:xfrm`；`position`、`size`、`rotation` 與翻轉是版面配置
    /// 或母片上對應佔位框的值。
    case inherited
    /// 投影片沒有 `a:xfrm`，也查不到要沿用的位置：版面配置沒有對應的佔位框
    /// （這時不再查母片），或有對應的框但它與母片都沒寫位置；群組裡的佔位框
    /// 不查，也是這個值。`position` 與 `size`
    /// 維持 0，`PptxWriter` 不寫 `a:xfrm`，不會憑空寫出一個 0 × 0 的框。
    /// 要給它位置時四個值一起設定（`setGeometry`）。
    case missing
}

/// 一個 `a:xfrm` 的五個值。
struct Transform {
    var position = Position()
    var size = Size()
    var rotation = 0
    var flipHorizontal = false
    var flipVertical = false

    func hasSameValues(as other: Transform) -> Bool {
        position.x == other.position.x && position.y == other.position.y
            && size.width == other.size.width && size.height == other.size.height
            && rotation == other.rotation
            && flipHorizontal == other.flipHorizontal && flipVertical == other.flipVertical
    }
}

/// 投影片沒有寫 `a:xfrm` 的元素，讀檔時得到的值與它的來源。目前的值與它不同，
/// 就表示有人設定過位置，來源變成 `.explicit`。
struct UnownedTransform {
    let source: TransformSource
    let transform: Transform

    func source(ofCurrent current: Transform) -> TransformSource {
        current.hasSameValues(as: transform) ? source : .explicit
    }
}
