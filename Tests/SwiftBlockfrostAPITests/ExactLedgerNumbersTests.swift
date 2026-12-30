import Testing
import OpenAPIRuntime
import Foundation
import HTTPTypes
@testable import SwiftBlockfrostAPI

/// Replies to every request with the same canned JSON body.
private struct CannedJSONTransport: ClientTransport {
    let json: String

    func send(
        _ request: HTTPTypes.HTTPRequest,
        body: OpenAPIRuntime.HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPTypes.HTTPResponse, OpenAPIRuntime.HTTPBody?) {
        (
            HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]),
            HTTPBody(json)
        )
    }
}

/// A client whose every response is `json`, decoded through the generated
/// OpenAPIRuntime pipeline exactly as a live response would be.
private func client(returning json: String) -> Client {
    Client(
        serverURL: URL(string: "https://cardano-mainnet.blockfrost.io/api/v0")!,
        transport: CannedJSONTransport(json: json)
    )
}

private func exact(_ text: String) -> Decimal {
    Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))!
}

/// A named field and the exact decimal text the fixture sends for it.
struct RatioCase: Sendable, CustomTestStringConvertible {
    let field: String
    let text: String
    var testDescription: String { "\(field) = \(text)" }
}

/// A named field and the unsigned integer the fixture sends for it.
struct UIntCase: Sendable, CustomTestStringConvertible {
    let field: String
    let value: UInt64
    var testDescription: String { "\(field) = \(value)" }
}

// MARK: - Fixtures

/// Mainnet-shaped `/epochs/latest/parameters` with some values pushed to edges
/// that a Double or Int32 could not hold.
private let epochParametersJSON = """
{
  "epoch": 575,
  "min_fee_a": 44,
  "min_fee_b": 155381,
  "max_block_size": 90112,
  "max_tx_size": 16384,
  "max_block_header_size": 1100,
  "key_deposit": "2000000",
  "pool_deposit": "500000000",
  "e_max": 18,
  "n_opt": 18446744073709551615,
  "a0": 0.3,
  "rho": 0.003,
  "tau": 0.2,
  "decentralisation_param": 0,
  "extra_entropy": null,
  "protocol_major_ver": 10,
  "protocol_minor_ver": 0,
  "min_utxo": "4310",
  "min_pool_cost": "170000000",
  "nonce": "1a3be38bcbb7911969283716ad7aa550250226b76a61fc51cc9a9a35d9276d81",
  "cost_models": {"PlutusV1": {"addInteger-cpu-arguments-intercept": 205665}},
  "cost_models_raw": {
    "PlutusV1": [205665, 812, 1, 1000],
    "PlutusV3": [100788, 420, -1, 9223372036854775807, -9223372036854775808]
  },
  "price_mem": 0.0577,
  "price_step": 0.0000721,
  "max_tx_ex_mem": "14000000",
  "max_tx_ex_steps": "10000000000",
  "max_block_ex_mem": "62000000",
  "max_block_ex_steps": "20000000000",
  "max_val_size": "5000",
  "collateral_percent": 150,
  "max_collateral_inputs": 3,
  "coins_per_utxo_size": "4310",
  "coins_per_utxo_word": "4310",
  "pvt_motion_no_confidence": 0.51,
  "pvt_committee_normal": 0.51,
  "pvt_committee_no_confidence": 0.51,
  "pvt_hard_fork_initiation": 0.51,
  "dvt_motion_no_confidence": 0.67,
  "dvt_committee_normal": 0.6666666666666666666667,
  "dvt_committee_no_confidence": 0.6,
  "dvt_update_to_constitution": 0.75,
  "dvt_hard_fork_initiation": 0.6,
  "dvt_p_p_network_group": 0.67,
  "dvt_p_p_economic_group": 0.67,
  "dvt_p_p_technical_group": 0.67,
  "dvt_p_p_gov_group": 0.75,
  "dvt_treasury_withdrawal": 0.67,
  "committee_min_size": "7",
  "committee_max_term_length": "146",
  "gov_action_lifetime": "6",
  "gov_action_deposit": "100000000000",
  "drep_deposit": "500000000",
  "drep_activity": "20",
  "pvtpp_security_group": 0.51,
  "pvt_p_p_security_group": 0.51,
  "min_fee_ref_script_cost_per_byte": 15
}
"""

/// A parameter-change proposal that only touches a few parameters.
private let proposalParametersJSON = """
{
  "id": "gov_action1zhuz5djmmmjg8f9s8pe6grfc98xg3szglums8cgm6qwancp4eytqqmpu0pr",
  "tx_hash": "15f82a365bdee483a4b03873a40d3829cc88c048ff3703e11bd01dd9e035c916",
  "cert_index": 0,
  "parameters": {
    "epoch": null,
    "min_fee_a": null,
    "min_fee_b": null,
    "max_block_size": null,
    "max_tx_size": 16384,
    "max_block_header_size": null,
    "key_deposit": null,
    "pool_deposit": null,
    "e_max": null,
    "n_opt": null,
    "a0": null,
    "rho": null,
    "tau": null,
    "decentralisation_param": null,
    "extra_entropy": null,
    "protocol_major_ver": null,
    "protocol_minor_ver": null,
    "min_utxo": null,
    "min_pool_cost": null,
    "cost_models": {"PlutusV3": [100788, 420, -5]},
    "price_mem": 0.0577,
    "price_step": 0.0000721,
    "max_tx_ex_mem": null,
    "max_tx_ex_steps": null,
    "max_block_ex_mem": null,
    "max_block_ex_steps": null,
    "max_val_size": null,
    "collateral_percent": null,
    "max_collateral_inputs": null,
    "coins_per_utxo_size": null,
    "coins_per_utxo_word": null,
    "pvt_motion_no_confidence": null,
    "pvt_committee_normal": null,
    "pvt_committee_no_confidence": null,
    "pvt_hard_fork_initiation": null,
    "dvt_motion_no_confidence": null,
    "dvt_committee_normal": null,
    "dvt_committee_no_confidence": null,
    "dvt_update_to_constitution": null,
    "dvt_hard_fork_initiation": null,
    "dvt_p_p_network_group": null,
    "dvt_p_p_economic_group": null,
    "dvt_p_p_technical_group": null,
    "dvt_p_p_gov_group": null,
    "dvt_treasury_withdrawal": null,
    "committee_min_size": null,
    "committee_max_term_length": null,
    "gov_action_lifetime": null,
    "gov_action_deposit": null,
    "drep_deposit": null,
    "drep_activity": null,
    "pvtpp_security_group": null,
    "pvt_p_p_security_group": null,
    "min_fee_ref_script_cost_per_byte": 44.5
  }
}
"""

/// Genesis of a fast test network: 0.2 s slots, which an `Int` cannot hold.
private let genesisJSON = """
{
  "active_slots_coefficient": 0.05,
  "update_quorum": 5,
  "max_lovelace_supply": "45000000000000000",
  "network_magic": 4294967295,
  "epoch_length": 432000,
  "system_start": 1506203091,
  "slots_per_kes_period": 129600,
  "slot_length": 0.2,
  "max_kes_evolutions": 62,
  "security_param": 2160
}
"""

private let networkErasJSON = """
[
  {
    "start": {"time": 0, "slot": 0, "epoch": 0},
    "end": {"time": 89856000, "slot": 4492800, "epoch": 208},
    "parameters": {"epoch_length": 21600, "slot_length": 20, "safe_zone": 4320}
  },
  {
    "start": {"time": 89856000, "slot": 4492800, "epoch": 208},
    "end": {"time": 101952000, "slot": 16588800, "epoch": 236},
    "parameters": {"epoch_length": 432000, "slot_length": 0.2, "safe_zone": 129600}
  }
]
"""

private let committeeJSON = """
{
  "gov_action_id": null,
  "proposal_tx_hash": null,
  "proposal_index": null,
  "is_dissolved": false,
  "quorum": {"numerator": 2, "denominator": 18446744073709551615},
  "members": []
}
"""

private let poolsExtendedJSON = """
[
  {
    "pool_id": "pool19u64770wqp6s95gkajc8udheske5e6ljmpq33awxk326zjaza0q",
    "hex": "2f355f79ee007502d116ecb07e36f985b34cebf2d84118f5c6b455a1",
    "active_stake": "1541200000",
    "live_stake": "1541400000",
    "live_saturation": 0.93,
    "blocks_minted": 69,
    "declared_pledge": "5000000000",
    "margin_cost": 0.0000721,
    "fixed_cost": "340000000",
    "metadata": null
  }
]
"""

private let poolDetailJSON = """
{
  "pool_id": "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy",
  "hex": "0f292fcaa02b8b2f9b3c8f9fd8e0bb21abedb692a6d5058df3ef2735",
  "vrf_key": "0b5245f9934ec2151116fb8ec00f35fd00e0aa3b075c4ed12cce440f999d8233",
  "blocks_minted": 69,
  "blocks_epoch": 4,
  "live_stake": "6900000000",
  "live_size": 0.42,
  "live_saturation": 0.93,
  "live_delegators": 127,
  "active_stake": "4200000000",
  "active_size": 0.43,
  "declared_pledge": "5000000000",
  "live_pledge": "5000000001",
  "margin_cost": 0.0577,
  "fixed_cost": "340000000",
  "reward_account": "stake1uxkptsa4lkr55jleztw43t37vgdn88l6ghclfwuxld2eykgpgvg3f",
  "owners": [],
  "registration": [],
  "retirement": [],
  "calidus_key": null
}
"""

private let poolUpdatesJSON = """
[
  {
    "cert_index": 0,
    "pool_id": "pool1pu5jlj4q9w9jlxeu370a3c9myx47md5j5m2str0naunn2q3lkdy",
    "vrf_key": "0b5245f9934ec2151116fb8ec00f35fd00e0aa3b075c4ed12cce440f999d8233",
    "pledge": "5000000000",
    "margin_cost": 0.015,
    "fixed_cost": "340000000",
    "reward_account": "stake1uxkptsa4lkr55jleztw43t37vgdn88l6ghclfwuxld2eykgpgvg3f",
    "owners": [],
    "metadata": null,
    "relays": [],
    "active_epoch": 210
  }
]
"""

private let txUtxosJSON = """
{
  "hash": "1e043f100dce12d107f679685acd2fc0610e10f72a92d412794c9773d11d8477",
  "inputs": [],
  "outputs": [
    {
      "address": "addr1q9ld26v2lv8wvrxxmvg90pn8n8n5k6tdst06q2s856rwmvnueldzuuqmnsye359fqrk8hwvenjnqultn7djtrlft7jnq7dy7wv",
      "amount": [
        {"unit": "lovelace", "quantity": "18446744073709551615"},
        {"unit": "b0d07d45fe9514f80213f4020e5a61241458be626841cde717cb38a7e6e6f7768", "quantity": "18446744073709551615"}
      ],
      "output_index": 0,
      "data_hash": null,
      "inline_datum": null,
      "collateral": false,
      "reference_script_hash": null
    }
  ]
}
"""

// MARK: - Tests

@Suite("Exact ledger numbers")
struct ExactLedgerNumbersTests {

    static let epochRatios: [RatioCase] = [
        RatioCase(field: "a0", text: "0.3"),
        RatioCase(field: "rho", text: "0.003"),
        RatioCase(field: "tau", text: "0.2"),
        RatioCase(field: "decentralisation_param", text: "0"),
        RatioCase(field: "price_mem", text: "0.0577"),
        RatioCase(field: "price_step", text: "0.0000721"),
        RatioCase(field: "pvt_motion_no_confidence", text: "0.51"),
        RatioCase(field: "dvt_committee_normal", text: "0.6666666666666666666667"),
        RatioCase(field: "dvt_update_to_constitution", text: "0.75"),
        RatioCase(field: "pvt_p_p_security_group", text: "0.51"),
        RatioCase(field: "min_fee_ref_script_cost_per_byte", text: "15"),
    ]

    static let epochIntegers: [UIntCase] = [
        UIntCase(field: "min_fee_a", value: 44),
        UIntCase(field: "min_fee_b", value: 155_381),
        UIntCase(field: "max_block_size", value: 90_112),
        UIntCase(field: "max_tx_size", value: 16_384),
        UIntCase(field: "max_block_header_size", value: 1_100),
        UIntCase(field: "e_max", value: 18),
        UIntCase(field: "n_opt", value: UInt64.max),
        UIntCase(field: "protocol_major_ver", value: 10),
        UIntCase(field: "protocol_minor_ver", value: 0),
        UIntCase(field: "collateral_percent", value: 150),
        UIntCase(field: "max_collateral_inputs", value: 3),
    ]

    private func epochParameters() async throws -> Components.Schemas.EpochParamContent {
        try await client(returning: epochParametersJSON).getEpochsLatestParameters().ok.body.json
    }

    @Test("Epoch parameter ratios decode as exact Decimals", arguments: epochRatios)
    func epochRatio(_ ratio: RatioCase) async throws {
        let p = try await epochParameters()
        let actual: [String: Decimal?] = [
            "a0": p.a0,
            "rho": p.rho,
            "tau": p.tau,
            "decentralisation_param": p.decentralisationParam,
            "price_mem": p.priceMem,
            "price_step": p.priceStep,
            "pvt_motion_no_confidence": p.pvtMotionNoConfidence,
            "dvt_committee_normal": p.dvtCommitteeNormal,
            "dvt_update_to_constitution": p.dvtUpdateToConstitution,
            "pvt_p_p_security_group": p.pvtPPSecurityGroup,
            "min_fee_ref_script_cost_per_byte": p.minFeeRefScriptCostPerByte,
        ]
        let value = try #require(actual[ratio.field] ?? nil)
        #expect(value == exact(ratio.text))
        #expect(value.description == ratio.text)
    }

    @Test("price_step 0.0000721 keeps significand 721 and exponent -7")
    func priceStepIsExact() async throws {
        let priceStep = try #require(try await epochParameters().priceStep)
        #expect(priceStep.significand == 721)
        #expect(priceStep.exponent == -7)
        // The Double path would not round-trip to the same Decimal.
        #expect(priceStep == exact("0.0000721"))
    }

    @Test("Epoch parameter integers decode as UInt64", arguments: epochIntegers)
    func epochInteger(_ integer: UIntCase) async throws {
        let p = try await epochParameters()
        let actual: [String: UInt64?] = [
            "min_fee_a": p.minFeeA,
            "min_fee_b": p.minFeeB,
            "max_block_size": p.maxBlockSize,
            "max_tx_size": p.maxTxSize,
            "max_block_header_size": p.maxBlockHeaderSize,
            "e_max": p.eMax,
            "n_opt": p.nOpt,
            "protocol_major_ver": p.protocolMajorVer,
            "protocol_minor_ver": p.protocolMinorVer,
            "collateral_percent": p.collateralPercent,
            "max_collateral_inputs": p.maxCollateralInputs,
        ]
        #expect(actual[integer.field] == integer.value)
    }

    @Test("Raw cost models decode as signed Int64 lists, including negatives")
    func costModelsRaw() async throws {
        let raw = try #require(try await epochParameters().costModelsRaw).additionalProperties
        #expect(raw["PlutusV1"] == [205_665, 812, 1, 1000])
        #expect(raw["PlutusV3"] == [100_788, 420, -1, Int64.max, Int64.min])
    }

    @Test("Proposal parameter changes decode exactly and keep nulls")
    func proposalParameters() async throws {
        let response = try await client(returning: proposalParametersJSON)
            .getGovernanceProposalsGovActionIdParameters(path: .init(govActionId: "gov_action1"))
            .ok.body.json
        let p = response.parameters
        #expect(p.priceMem == exact("0.0577"))
        #expect(p.priceStep == exact("0.0000721"))
        #expect(p.minFeeRefScriptCostPerByte == exact("44.5"))
        #expect(p.maxTxSize == 16_384)
        #expect(p.minFeeA == nil)
        #expect(p.a0 == nil)
        #expect(p.collateralPercent == nil)
        #expect(p.costModels?.additionalProperties["PlutusV3"] == [100_788, 420, -5])
    }

    @Test("Genesis keeps a sub-second slot length and the full network magic")
    func genesis() async throws {
        let g = try await client(returning: genesisJSON).getGenesis().ok.body.json
        #expect(g.activeSlotsCoefficient == exact("0.05"))
        #expect(g.activeSlotsCoefficient.description == "0.05")
        #expect(g.slotLength == exact("0.2"))
        #expect(g.networkMagic == 4_294_967_295)
        #expect(g.updateQuorum == 5)
        #expect(g.epochLength == 432_000)
        #expect(g.slotsPerKesPeriod == 129_600)
        #expect(g.maxKesEvolutions == 62)
        #expect(g.securityParam == 2160)
    }

    @Test("Network era parameters decode slot length as Decimal")
    func networkEras() async throws {
        let eras = try await client(returning: networkErasJSON).getNetworkEras().ok.body.json
        #expect(eras.count == 2)
        #expect(eras[0].parameters.slotLength == 20)
        #expect(eras[0].parameters.epochLength == 21_600)
        #expect(eras[0].parameters.safeZone == 4_320)
        #expect(eras[1].parameters.slotLength == exact("0.2"))
    }

    @Test("Committee quorum is an exact UInt64 fraction")
    func committeeQuorum() async throws {
        let committee = try await client(returning: committeeJSON).getGovernanceCommittee().ok.body.json
        #expect(committee.quorum.numerator == 2)
        #expect(committee.quorum.denominator == UInt64.max)
    }

    @Test("Pool margins decode as exact Decimals")
    func poolMargins() async throws {
        let extended = try await client(returning: poolsExtendedJSON).getPoolsExtended().ok.body.json
        #expect(extended.first?.marginCost == exact("0.0000721"))

        let pool = try await client(returning: poolDetailJSON)
            .getPoolsPoolId(path: .init(poolId: "pool1"))
            .ok.body.json
        #expect(pool.marginCost == exact("0.0577"))

        let updates = try await client(returning: poolUpdatesJSON)
            .getTxsHashPoolUpdates(path: .init(hash: "00"))
            .ok.body.json
        #expect(updates.first?.marginCost == exact("0.015"))
    }

    @Test("Output quantities stay exact strings up to 2^64-1")
    func outputQuantities() async throws {
        let utxos = try await client(returning: txUtxosJSON)
            .getTxsHashUtxos(path: .init(hash: "00"))
            .ok.body.json
        let amounts = try #require(utxos.outputs.first?.amount)
        #expect(amounts.map(\.quantity) == ["18446744073709551615", "18446744073709551615"])
        #expect(amounts.map { UInt64($0.quantity) } == [UInt64.max, UInt64.max])
    }

    @Test("Additional UTxO values encode lovelace and token quantities exactly")
    func evaluateUtxoValueEncoding() throws {
        typealias Value = Operations.PostUtilsTxsEvaluateUtxos.Input.Body.JsonPayload
            .AdditionalUtxoSetPayloadPayloadPayload.Value2Payload.ValuePayload
        let value = Value(
            coins: UInt64.max,
            assets: .init(additionalProperties: ["b0d07d45fe9514f80213f4020e5a61241458be626841cde717cb38a7.6e7574636f696e": UInt64.max])
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(value), as: UTF8.self)
        #expect(json == #"{"assets":{"b0d07d45fe9514f80213f4020e5a61241458be626841cde717cb38a7.6e7574636f696e":18446744073709551615},"coins":18446744073709551615}"#)
        #expect(try JSONDecoder().decode(Value.self, from: Data(json.utf8)) == value)
    }

    @Test("A quantity above 2^64-1 is rejected rather than rounded")
    func overflowRejected() async throws {
        let tooBig = genesisJSON.replacingOccurrences(of: "\"security_param\": 2160", with: "\"security_param\": 18446744073709551616")
        await #expect(throws: (any Error).self) {
            _ = try await client(returning: tooBig).getGenesis().ok.body.json
        }
    }

    @Test("governance_description keeps 22-digit decimals and UInt64.max exact, bools stay bools")
    func governanceDescription() async throws {
        let json = """
        {
          "id": "gov_action1zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zyg3zygsq6dmejn",
          "tx_hash": "2dd15e0ef6e6a17841cb9541c27724072ce4d4b79b91e58432fbaa32d9572531",
          "cert_index": 0,
          "governance_type": "parameter_change",
          "governance_description": {
            "tag": "ParameterChange",
            "contents": [
              null,
              {"poolVotingThresholds": {"ppSecurityGroup": 0.5100000000000000000001}, "maxTxSize": 18446744073709551615},
              true,
              false,
              1,
              0,
              [-7, "text"]
            ]
          },
          "deposit": "100000000000",
          "return_address": "stake1uxqh9rn76n8nynsnyvf4ulndjv0srcc8jtvumut3989cqmgjt49h6",
          "ratified_epoch": null,
          "enacted_epoch": null,
          "dropped_epoch": null,
          "expired_epoch": null,
          "expiration": 560
        }
        """
        let proposal = try await client(returning: json)
            .getGovernanceProposalsGovActionId(path: .init(govActionId: "x"))
            .ok.body.json
        let description = try #require(proposal.governanceDescription)
        #expect(description["tag"] == .string("ParameterChange"))
        guard case .array(let contents) = try #require(description["contents"]) else {
            Issue.record("contents is not an array")
            return
        }
        #expect(contents.count == 7)
        #expect(contents[0] == .null)
        let change = contents[1]
        #expect(change["poolVotingThresholds"]?["ppSecurityGroup"] == .number(exact("0.5100000000000000000001")))
        #expect(change["maxTxSize"] == .number(Decimal(UInt64.max)))
        #expect(change["maxTxSize"] == .number(exact("18446744073709551615")))
        #expect(contents[2] == .bool(true))
        #expect(contents[3] == .bool(false))
        #expect(contents[4] == .number(1))
        #expect(contents[5] == .number(0))
        #expect(contents[6] == .array([.number(-7), .string("text")]))
    }

    @Test("A null governance_description decodes as nil")
    func governanceDescriptionNull() async throws {
        let json = """
        {"id": "g", "tx_hash": "00", "cert_index": 0, "governance_type": "info_action",
         "governance_description": null, "deposit": "0", "return_address": "stake1",
         "ratified_epoch": null, "enacted_epoch": null, "dropped_epoch": null,
         "expired_epoch": null, "expiration": 1}
        """
        let proposal = try await client(returning: json)
            .getGovernanceProposalsGovActionId(path: .init(govActionId: "x"))
            .ok.body.json
        #expect(proposal.governanceDescription == nil)
    }

    @Test("Datum JSON keeps big integers exact")
    func datumJSON() async throws {
        let datum = try await client(returning: #"{"json_value": {"int": 340282366920938463463374607431768211455}}"#)
            .getScriptsDatumDatumHash(path: .init(datumHash: "00"))
            .ok.body.json
        #expect(datum.jsonValue["int"] == .number(exact("340282366920938463463374607431768211455")))
    }

    @Test("LedgerJSON round-trips through JSONEncoder exactly")
    func ledgerJSONRoundTrip() throws {
        let value = LedgerJSON.object([
            "big": .number(Decimal(UInt64.max)),
            "ratio": .number(exact("0.5100000000000000000001")),
            "flag": .bool(true),
            "none": .null,
            "list": .array([.string("a"), .number(-1)]),
        ])
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(LedgerJSON.self, from: data) == value)
    }

    @Test("Transaction and asset metadata keep integers outside Int64", arguments: ["18446744073709551615", "-9223372036854775809"])
    func metadata(number: String) async throws {
        let expected = LedgerJSON.number(exact(number))
        let rows = try await client(returning: #"[{"label": "674", "json_metadata": {"n": \#(number)}}, {"label": "1", "json_metadata": \#(number)}]"#)
            .getTxsHashMetadata(path: .init(hash: "00")).ok.body.json
        #expect(rows.first?.jsonMetadata["n"] == expected)
        #expect(rows.last?.jsonMetadata == expected)

        let labelled = try await client(returning: #"[{"tx_hash": "00", "json_metadata": [\#(number)]}, {"tx_hash": "01", "json_metadata": null}]"#)
            .getMetadataTxsLabelsLabel(path: .init(label: "674")).ok.body.json
        #expect(labelled.first?.jsonMetadata == .array([expected]))
        #expect(labelled.last?.jsonMetadata == nil)
    }
}
