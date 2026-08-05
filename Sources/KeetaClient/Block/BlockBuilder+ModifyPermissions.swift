import Foundation

public extension BlockBuilder {

    // MARK: Grant

    static func grantPermissionsBlock(
        flags: [Permission.BaseFlag],
        account: Account,
        to principal: Account,
        signer: Account? = nil,
        api: KeetaApi
    ) async throws -> Block {
        let previous = try await api.balance(for: account).currentHeadBlock
        return try grantPermissionsBlock(
            flags: flags,
            account: account,
            to: principal,
            signer: signer,
            previous: previous,
            networkId: api.networkId
        )
    }

    static func grantPermissionsBlock(
        flags: [Permission.BaseFlag],
        account: Account,
        to principal: Account,
        signer: Account? = nil,
        previous: String?,
        networkId: NetworkID
    ) throws -> Block {
        let modifyPermission = ModifyPermissionsOperation(
            principal: principal,
            method: .set,
            permission: Permission(baseFlags: flags).withAccess()
        )
        return try modifyPermissionsBlock(
            operation: modifyPermission,
            account: account,
            signer: signer,
            previous: previous,
            networkId: networkId
        )
    }

    // MARK: Remove

    static func removePermissionsBlock(
        flags: [Permission.BaseFlag],
        account: Account,
        from principal: Account,
        signer: Account? = nil,
        api: KeetaApi
    ) async throws -> Block {
        let previous = try await api.balance(for: account).currentHeadBlock
        return try removePermissionsBlock(
            flags: flags,
            account: account,
            from: principal,
            signer: signer,
            previous: previous,
            networkId: api.networkId
        )
    }

    static func removePermissionsBlock(
        flags: [Permission.BaseFlag],
        account: Account,
        from principal: Account,
        signer: Account? = nil,
        previous: String?,
        networkId: NetworkID
    ) throws -> Block {
        let modifyPermission = ModifyPermissionsOperation(
            principal: principal,
            method: .subtract,
            permission: Permission(baseFlags: flags)
        )
        return try modifyPermissionsBlock(
            operation: modifyPermission,
            account: account,
            signer: signer,
            previous: previous,
            networkId: networkId
        )
    }

    // MARK: Shared

    private static func modifyPermissionsBlock(
        operation: ModifyPermissionsOperation,
        account: Account,
        signer: Account?,
        previous: String?,
        networkId: NetworkID
    ) throws -> Block {
        try BlockBuilder()
            .start(from: previous, network: networkId)
            .add(account: account)
            .add(signer: signer)
            .add(operation: operation)
            .seal()
    }
}
