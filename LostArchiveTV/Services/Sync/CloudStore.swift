//
//  CloudStore.swift
//  LostArchiveTV
//

import Foundation

/// What the store tells about changes that this device did not make.
enum CloudChange: Equatable {
    case arrived(keys: [String])
    /// The first download has replaced values. Own pages may be gone.
    case initialDownload
    /// Something did not fit
    case quota
    /// Another iCloud account, or none
    case account
}

/// A place that carries values between the devices of one person.
///
/// It promises little: values can be late, old or missing, and nothing says whether everything has arrived.
/// So nothing may be concluded from what is not there.
@MainActor
protocol CloudStore: AnyObject {
    /// Every data value in the store, under any key
    func values() -> [String: Data]
    /// Nil removes the value. A value can be refused without an error, so read it back.
    func set(_ data: Data?, forKey key: String)
    /// False means that the app may not use iCloud. True proves nothing.
    @discardableResult func synchronize() -> Bool
    var onChange: ((CloudChange) -> Void)? { get set }
}
