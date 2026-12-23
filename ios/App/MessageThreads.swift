import Foundation

struct SmsThread: Identifiable, Equatable, Sendable {
    let id: String
    let number: String
    let items: [SmsItem]
    let unreadCount: Int

    var latest: SmsItem? { items.first }

    // The list's copy button must match its visible preview, never a previous unread code.
    var latestOtpCode: String? { latest?.otpCode }

    static let unknownNumberLabel = "未知号码"

    static func isUnknown(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == unknownNumberLabel
    }

    static func groups(_ items: [SmsItem], unreadOnly: Bool = false) -> [SmsThread] {
        struct Bucket {
            let id: String
            let number: String
            var items: [SmsItem]
            var unreadCount: Int
        }

        var buckets: [Bucket] = []
        buckets.reserveCapacity(items.count)
        var indexByNumber: [String: Int] = [:]
        var usedUnknownIDs = Set<String>()

        for (offset, item) in items.enumerated() {
            let trimmed = item.number.trimmingCharacters(in: .whitespacesAndNewlines)
            let isUnread = item.tag == .unread

            if isUnknown(trimmed) {
                let baseID = item.id.isEmpty ? "unknown#\(offset)" : "unknown:\(item.id)"
                let uniqueID = usedUnknownIDs.insert(baseID).inserted ? baseID : "\(baseID)#\(offset)"
                buckets.append(Bucket(
                    id: uniqueID,
                    number: unknownNumberLabel,
                    items: [item],
                    unreadCount: isUnread ? 1 : 0
                ))
            } else if let idx = indexByNumber[trimmed] {
                buckets[idx].items.append(item)
                if isUnread { buckets[idx].unreadCount += 1 }
            } else {
                indexByNumber[trimmed] = buckets.count
                buckets.append(Bucket(
                    id: "number:\(trimmed)",
                    number: trimmed,
                    items: [item],
                    unreadCount: isUnread ? 1 : 0
                ))
            }
        }

        let threads = buckets.map {
            SmsThread(id: $0.id, number: $0.number, items: $0.items, unreadCount: $0.unreadCount)
        }
        return unreadOnly ? threads.filter { $0.unreadCount > 0 } : threads
    }
}
