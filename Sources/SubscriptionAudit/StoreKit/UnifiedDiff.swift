import Foundation

public enum UnifiedDiff {
    enum Operation: Equatable {
        case equal(Int, Int)
        case delete(Int)
        case insert(Int)
    }

    public static func make(old: String, new: String, oldLabel: String, newLabel: String, context: Int = 3) -> String {
        let a = lines(old)
        let b = lines(new)
        let operations = script(a, b)
        guard operations.contains(where: { if case .equal = $0 { return false } else { return true } }) else {
            return ""
        }
        let changes = operations.indices.filter { if case .equal = operations[$0] { return false } else { return true } }
        var groups: [[Int]] = []
        for change in changes {
            if let last = groups.last?.last, change - last <= context * 2 + 1 {
                groups[groups.count - 1].append(change)
            } else {
                groups.append([change])
            }
        }
        var output = ["--- \(oldLabel)", "+++ \(newLabel)"]
        for group in groups {
            let hunkStart = max(group.first! - context, 0)
            let hunkEnd = min(group.last! + context + 1, operations.count)
            let hunk = Array(operations[hunkStart..<hunkEnd])
            output.append(header(hunk, operations: operations, start: hunkStart))
            for operation in hunk {
                switch operation {
                case .equal(let i, _): output.append(" " + a[i])
                case .delete(let i): output.append("-" + a[i])
                case .insert(let j): output.append("+" + b[j])
                }
            }
        }
        return output.joined(separator: "\n") + "\n"
    }

    private static func header(_ hunk: [Operation], operations: [Operation], start: Int) -> String {
        var oldStart = 0
        var newStart = 0
        for operation in operations[..<start] {
            switch operation {
            case .equal: oldStart += 1; newStart += 1
            case .delete: oldStart += 1
            case .insert: newStart += 1
            }
        }
        var oldCount = 0
        var newCount = 0
        for operation in hunk {
            switch operation {
            case .equal: oldCount += 1; newCount += 1
            case .delete: oldCount += 1
            case .insert: newCount += 1
            }
        }
        let oldRange = oldCount == 0 ? "\(oldStart),0" : (oldCount == 1 ? "\(oldStart + 1)" : "\(oldStart + 1),\(oldCount)")
        let newRange = newCount == 0 ? "\(newStart),0" : (newCount == 1 ? "\(newStart + 1)" : "\(newStart + 1),\(newCount)")
        return "@@ -\(oldRange) +\(newRange) @@"
    }

    static func lines(_ text: String) -> [String] {
        var result = text.components(separatedBy: "\n")
        if result.last == "" {
            result.removeLast()
        }
        return result
    }

    static func script(_ a: [String], _ b: [String]) -> [Operation] {
        var ids: [String: Int] = [:]
        func intern(_ line: String) -> Int {
            if let id = ids[line] {
                return id
            }
            ids[line] = ids.count
            return ids.count - 1
        }
        let x = a.map(intern)
        let y = b.map(intern)
        var operations: [Operation] = []
        operations.reserveCapacity(x.count + y.count)
        compare(x, x.startIndex, x.endIndex, y, y.startIndex, y.endIndex, into: &operations)
        return grouped(operations)
    }

    private static func compare(_ a: [Int], _ aLow: Int, _ aHigh: Int, _ b: [Int], _ bLow: Int, _ bHigh: Int, into operations: inout [Operation]) {
        var aLow = aLow
        var bLow = bLow
        while aLow < aHigh, bLow < bHigh, a[aLow] == b[bLow] {
            operations.append(.equal(aLow, bLow))
            aLow += 1
            bLow += 1
        }
        var common = 0
        while aLow < aHigh - common, bLow < bHigh - common, a[aHigh - 1 - common] == b[bHigh - 1 - common] {
            common += 1
        }
        let aEnd = aHigh - common
        let bEnd = bHigh - common
        if aLow == aEnd {
            operations += (bLow..<bEnd).map(Operation.insert)
        } else if bLow == bEnd {
            operations += (aLow..<aEnd).map(Operation.delete)
        } else if let middle = split(a, aLow, aEnd, b, bLow, bEnd) {
            compare(a, aLow, middle.x, b, bLow, middle.y, into: &operations)
            compare(a, middle.x, aEnd, b, middle.y, bEnd, into: &operations)
        } else {
            operations += (aLow..<aEnd).map(Operation.delete)
            operations += (bLow..<bEnd).map(Operation.insert)
        }
        for k in 0..<common {
            operations.append(.equal(aEnd + k, bEnd + k))
        }
    }

    private static func split(_ a: [Int], _ aLow: Int, _ aHigh: Int, _ b: [Int], _ bLow: Int, _ bHigh: Int) -> (x: Int, y: Int)? {
        let n = aHigh - aLow
        let m = bHigh - bLow
        let maxD = (n + m + 1) / 2
        let offset = maxD
        var forward = [Int](repeating: -1, count: 2 * maxD + 2)
        var backward = forward
        forward[offset + 1] = 0
        backward[offset + 1] = 0
        let delta = n - m
        let checkForward = delta % 2 != 0
        var forwardStart = 0
        var forwardEnd = 0
        var backwardStart = 0
        var backwardEnd = 0
        for d in 0..<maxD {
            var k = -d + forwardStart
            while k <= d - forwardEnd {
                let index = offset + k
                var x = k == -d || (k != d && forward[index - 1] < forward[index + 1]) ? forward[index + 1] : forward[index - 1] + 1
                var y = x - k
                while x < n, y < m, a[aLow + x] == b[bLow + y] {
                    x += 1
                    y += 1
                }
                forward[index] = x
                if x > n {
                    forwardEnd += 2
                } else if y > m {
                    forwardStart += 2
                } else if checkForward {
                    let other = offset + delta - k
                    if other >= 0, other < backward.count, backward[other] != -1, x >= n - backward[other] {
                        return (x: aLow + x, y: bLow + y)
                    }
                }
                k += 2
            }
            k = -d + backwardStart
            while k <= d - backwardEnd {
                let index = offset + k
                var x = k == -d || (k != d && backward[index - 1] < backward[index + 1]) ? backward[index + 1] : backward[index - 1] + 1
                var y = x - k
                while x < n, y < m, a[aHigh - 1 - x] == b[bHigh - 1 - y] {
                    x += 1
                    y += 1
                }
                backward[index] = x
                if x > n {
                    backwardEnd += 2
                } else if y > m {
                    backwardStart += 2
                } else if !checkForward {
                    let other = offset + delta - k
                    if other >= 0, other < forward.count, forward[other] != -1 {
                        let forwardX = forward[other]
                        let forwardY = offset + forwardX - other
                        if forwardX >= n - x {
                            return (x: aLow + forwardX, y: bLow + forwardY)
                        }
                    }
                }
                k += 2
            }
        }
        return nil
    }

    private static func grouped(_ operations: [Operation]) -> [Operation] {
        var result: [Operation] = []
        result.reserveCapacity(operations.count)
        var deletes: [Operation] = []
        var inserts: [Operation] = []
        for operation in operations {
            switch operation {
            case .equal:
                result += deletes
                result += inserts
                deletes.removeAll(keepingCapacity: true)
                inserts.removeAll(keepingCapacity: true)
                result.append(operation)
            case .delete:
                deletes.append(operation)
            case .insert:
                inserts.append(operation)
            }
        }
        return result + deletes + inserts
    }
}
