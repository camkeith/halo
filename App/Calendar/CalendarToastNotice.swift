/// A calendar change's toast as `NoticeCenter` posts it (add-calendar-editing D13).
extension CalendarToast {
    /// One key, so a newer change replaces the toast on screen.
    static let key = "calendar.change"

    var notice: NoticeCenter.FeatureToast {
        NoticeCenter.FeatureToast(
            key: Self.key, title: title, detail: detail, life: 10,
            primary: undo.map { undo in
                NoticeCenter.FeatureToast.Action(CalendarToastCopy.undo) {
                    undo()
                    return true
                }
            })
    }
}
