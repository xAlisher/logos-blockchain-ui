.pragma library

// What a node mines with unless the user says otherwise. Quick start writes
// these as they are; Advanced's PoW form starts from them. The node's own
// defaults are every CPU and 4 searches per block, which a desktop can't spare.
var maxThreads = 1
var maxTicketsPerBlock = 1
var claimTickSeconds = 10

// Who auto-claim pays when the config lists no targets: the keystore's PoWClaim
// key, up to 2 TestToken (default_claim_threshold in logos-blockchain's
// config/pow/serde.rs). A config only holds what differs from the defaults, so
// this is never in the file.
var nodeClaimKeyTitle = "PoWClaim"
var nodeClaimThreshold = "2000000000"

// That default as powConfigure's targets, from account rows ({ address, name,
// … }); empty when the keystore has no PoWClaim key.
function nodeDefaultTargets(accounts) {
    for (var i = 0; i < (accounts || []).length; ++i) {
        var account = accounts[i]
        if (account && account.name === nodeClaimKeyTitle)
            return [{ public_key: account.address, threshold: nodeClaimThreshold }]
    }
    return []
}

// The mining settings alone, in powConfigure's shape. Auto-claim targets are
// left out, which the module reads as "leave them as they are".
function configJson() {
    return JSON.stringify({
        max_threads: maxThreads,
        max_tickets_per_block: maxTicketsPerBlock,
        tick_seconds: claimTickSeconds
    })
}

// The network's total stake, until the node reports the live figure
// (logos-blockchain#4328): testnet's genesis stake, about 25,200 TestToken.
// Everyone's mining adds to the real total, so shares read a little high.
var networkStakeLepta = 25200 * 1e9

// "0.04", this stake's share of the network in percent, or "" when unknown.
function stakeSharePercent(stakeLepta) {
    var you = Number(stakeLepta || 0)
    if (!(you >= 0) || String(stakeLepta || "").length === 0)
        return ""
    return (you / networkStakeLepta * 100).toFixed(2)
}
