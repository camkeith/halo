"""Run named release fixture suites and require a pass for every mapped case."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from typing import cast


HOSTED_PEER_CASES = (
    "PeerSigningPolicyTests/refusesUntrustedPingPeer(checkOnClient:)",
    "PeerSigningPolicyTests/delayedPingCallbacksLeaveReplacementIntact()",
    "PeerSigningPolicyTests/admitsMatchingIdentifierBeforePing()",
    "SpeechServiceClientTests/refusesUntrustedSpeechPeerOnEachConnection(checkOnClient:)",
    "LLMPeerAdmissionTests/refusesUntrustedLLMPeerOnReconnect(checkOnClient:)",
    "LLMPeerAdmissionTests/delayedInterruptionLeavesReplacementAndItsGuardIntact()",
)
ENGINE_PEER_CASES = (
    "LLMServiceResponderTests/firstActivationWaitsForAppliedGuard(retire:)",
    "LLMServiceResponderTests/closingAnUnrelatedConnectionDoesNotReleaseTheGuard()",
    "LLMServiceResponderTests/refusedPeerCannotReleaseTheGuard()",
    "GPUGateTests/replacementHoldSurvivesOldOwnerTeardown()",
    "GPUGateTests/replacementHoldIgnoresItsOwnStaleRelease()",
    "GPUGateTests/aDifferentConnectionCannotRenewAnExpiredHold()",
)
XCODE_PEER_CASES = {"HaloAppTests": HOSTED_PEER_CASES, "HaloLLMEngineTests": ENGINE_PEER_CASES}
BOOL_ARMS = {"true", "false"}
HOSTED_LOCATION_CASES = {
    "DistributionLaunchTests/liveShippingProviderRemainsUnavailable()": set(),
    "DistributionLaunchTests/startsWithAnOpenCommittedWriter()": set(),
    "DistributionLaunchTests/deniesStartupWithoutCommittedWriter(denial:)": {".lockedKeys", ".missingReceipt"},
    "ShippingLocationTests/deniesStartupBeforeStoreAdmission(denial:)": {".peerPolicy", ".privateContainer", ".modelRoot"},
    "ReleaseTestHostStartupTests/hostedLaunchDoesNotStartLiveWork()": set(),
}
XCODE_LOCATION_CASES = {"HaloAppTests": HOSTED_LOCATION_CASES}
PACKAGE_ONLY_CASES = {
    'PeerSigningPolicyTests/rejectsMalformedTeam(_:)': {'""', '"ABC123"', '"ABCDEFGHIJK"', '"abcdef1234"',
                                                      '"ABCD1234"!"', '"ABCD1234ÉZ"'},
    'PeerSigningPolicyTests/rejectsWrongIdentifierWithOtherIdentityHeldFixed(peer:)': {'"app"', '"speech"', '"llm"'},
    'PeerSigningPolicyTests/pinsDeveloperIDApplicationChainTeamAndExactPeerIdentifiers()': set(),
}


CHOICE_ARMS = {".undecided", ".automatic", ".manual"}
UPDATE_POLICY_ARMS = {
    "everyStrictKeyIsRequired(_:)": {f'"{key}"' for key in (
        "SUFeedURL", "SUPublicEDKey", "SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction",
        "SUSignedFeedFailureExpirationInterval", "SUAllowsAutomaticUpdates")},
    "unsafeFeedURLsAreRefused(_:)": {f'"{url}"' for url in (
        "", "http://camkeith.github.io/halo/appcast.xml", "https://example.invalid/halo-offline/appcast.xml",
        "https://user:pass@camkeith.github.io/appcast.xml", "https://camkeith.github.io/appcast.xml?x=1",
        "https://camkeith.github.io/appcast.xml#top", "https://camkeith.github.io:8443/appcast.xml",
        "https://localhost/appcast.xml", "https://camkeith.github.io", "https://camkeith.github.io/a b.xml")},
    "malformedPublicKeysAreRefused(_:)": {f'"{key}"' for key in (
        "", "not base64", "AAAA", "A" * 42 + "==", "A" * 44, "PUAXw+hDiVqStwqnTRt+vJyYLM8uxJaMwM1V8Sr0Zgw")},
    "offlineRefusesEveryCheckWithoutChangingTheChoice(_:)": CHOICE_ARMS,
    "aBuildWithoutSettingsNeverContactsAnything(_:)": CHOICE_ARMS,
}
UPDATE_POLICY_CASES = (
    "strictSettingsAreAccepted()", "plainDistributionHasNoUpdater()", "automaticChecksKeyIsAbsentOrFalse()",
    "weakenedValuesAreRefused()",
    "noRequestBeforeTheFirstAnswer()", "automaticChecksAfterContinue()", "turnedOffKeepsLabeledManualChecks()",
    *UPDATE_POLICY_ARMS,
)


SUITES = {
    "harness": (
        "test_release_fixtures.FixtureGateTests.test_unknown_suite",
        "test_release_fixtures.FixtureGateTests.test_missing_case",
        "test_release_fixtures.FixtureGateTests.test_skipped_case",
        "test_release_fixtures.FixtureGateTests.test_failed_case",
        "test_release_fixtures.FixtureGateTests.test_complete_passing_suite",
        "test_release_fixtures.FixtureGateTests.test_pr_runs_only_the_selected_headless_release_suites_after_bootstrap",
        "test_release_fixtures.HostedPeerGateTests.test_package_success_cannot_substitute_for_a_hosted_peer_run",
        "test_release_fixtures.HostedPeerGateTests.test_package_peer_command_uses_a_network_fence_and_disables_resolution",
        "test_release_fixtures.HostedPeerGateTests.test_hosted_result_requires_each_case_to_pass",
        "test_release_fixtures.HostedPeerGateTests.test_peer_gate_requires_guard_admission_and_cleanup_cases",
        "test_release_fixtures.HostedPeerGateTests.test_hosted_receipt_binds_commit_and_result",
        "test_release_fixtures.HostedPeerGateTests.test_fresh_hosted_result_cannot_relabel_stale_products",
        "test_release_fixtures.HostedPeerGateTests.test_build_receipt_fingerprints_the_plan_host_and_test_bundle",
        "test_release_fixtures.HostedPeerGateTests.test_package_result_requires_each_argument",
        "test_release_fixtures.HostedLocationGateTests.test_requires_each_location_case_and_argument",
        "test_release_fixtures.HostedLocationGateTests.test_runs_exact_selection_from_a_verified_build",
        "test_release_fixtures.HostedLocationGateTests.test_refuses_missing_stale_or_changed_hosted_evidence",
    ),
    "distribution-graph": (
        "test_release_fixtures.DistributionGraphTests.test_distribution_archives_only_the_shipping_app",
        "test_release_fixtures.DistributionGraphTests.test_only_shipping_app_links_and_embeds_sparkle",
        "test_release_fixtures.DistributionGraphTests.test_only_distribution_copies_the_pinned_sparkle_license",
        "test_release_fixtures.DistributionGraphTests.test_peer_admission_sources_compile_in_the_halo_test_host",
        "test_release_fixtures.DistributionGraphTests.test_resolve_accepts_distribution_without_changing_default",
    ),
    "pins": (
        "test_release_fixtures.DistributionPinTests.test_only_sparkle_pin_added",
        "test_release_fixtures.DistributionPinTests.test_resolved_checkout_matches_the_reviewed_revision_and_license",
        "test_release_fixtures.DistributionPinTests.test_staged_sparkle_assets_match_reviewed_hashes_and_licenses",
    ),
    "lane-policy": (
        "test_release_fixtures.BuiltLaneTests.test_recent_product_without_same_source_evidence_is_rejected",
        "test_release_lane_evidence.LaneEvidenceTests.test_same_source_configurations_have_distinct_receipts",
        "test_release_lane_evidence.LaneEvidenceTests.test_refuses_recent_replacement_and_previous_commit",
        "test_release_lane_evidence.LaneEvidenceTests.test_dirty_build_inputs_refuse_before_build",
        "test_release_lane_evidence.LaneEvidenceTests.test_changed_source_during_build_leaves_no_receipt",
        "test_release_fixtures.LanePolicyTests.test_one_developer_id_signing_and_notarizing_path",
        "test_release_fixtures.LanePolicyTests.test_three_clean_lanes",
        "test_release_fixtures.LanePolicyTests.test_distribution_rejects_xctest_environment_path",
        "test_release_fixtures.LanePolicyTests.test_development_retains_xctest_environment_path",
        "test_release_fixtures.LanePolicyTests.test_rejects_service_link_and_nested_test_bundle",
        "test_release_fixtures.LanePolicyTests.test_plain_lanes_reject_test_runtime_linkage",
        "test_release_fixtures.LanePolicyTests.test_requires_distribution_link_and_helpers",
        "test_release_fixtures.LanePolicyTests.test_plain_lanes_reject_unlinked_test_runtime_images",
        "test_release_fixtures.LanePolicyTests.test_rejects_debug_entry_points_and_update_metadata",
        "test_release_fixtures.LoadedLaneTests.test_clean_loaded_images",
        "test_release_fixtures.LoadedLaneTests.test_static_pass_cannot_hide_runtime_only_loads",
        "test_release_fixtures.LoadedLaneTests.test_missing_trace_or_wrong_sparkle_location_fails",
        "test_release_fixtures.LoadedLaneTests.test_premain_requires_exit_marker_and_complete_image_records",
    ),
    "lanes": (
        "test_release_fixtures.BuiltLaneTests.test_debug",
        "test_release_fixtures.BuiltLaneTests.test_unsigned_release_layout",
        "test_release_fixtures.BuiltLaneTests.test_unsigned_distribution_archive",
    ),
    "lanes-runtime": (
        "test_release_fixtures.LoadedLaneTests.test_debug_loaded_images",
        "test_release_fixtures.LoadedLaneTests.test_distribution_loaded_images_at_maintenance_stop",
        "test_release_fixtures.LoadedLaneTests.test_release_loaded_images_before_main",
        "test_release_fixtures.LoadedLaneTests.test_services_loaded_images_before_main",
    ),
    "location-confinement": (
        "test_release_fixtures.LocationConfinementTests.test_app_only_library_key_and_service_model_group_are_allowed",
        "test_release_fixtures.LocationConfinementTests.test_service_cannot_receive_a_keychain_group",
        "test_release_fixtures.LocationConfinementTests.test_service_cannot_depend_on_halo_data",
        "test_release_fixtures.LocationConfinementTests.test_unreadable_service_entitlements_fail_closed",
        "test_release_fixtures.LocationConfinementTests.test_xcodegen_product_alias_is_retained_for_lint",
    ),
    "location": tuple(f"HaloAppTests.{case}" for case in HOSTED_LOCATION_CASES),
    "models": (
        "HaloModelsTests.ShippingModelRelocationTests/copiesPinnedModelWithFreshStampAndPreservesLegacyCache()",
        "HaloModelsTests.ShippingModelRelocationTests/rejectsCorruptBytesEvenWithMatchingLegacyStamp()",
        "HaloModelsTests.ShippingModelRelocationTests/preservesPartialStagingAndRefusesIncompleteInstall()",
        "HaloModelsTests.ShippingModelRelocationTests/interruptionBeforePublicationCleansScratchAndCanRetry()",
        "HaloModelsTests.ShippingModelRelocationTests/interruptedStampPublicationRetriesVerifiedExistingBytes()",
        "HaloModelsTests.ShippingModelRelocationTests/retiresAnIncompleteStageAfterProcessDeath()",
        "HaloModelsTests.ShippingModelRelocationTests/preservesAClaimedStageHeldByAnotherProcess()",
        "HaloModelsTests.ShippingModelRelocationTests/preservesUnclaimedMismatchedAndLinkedStages()",
        "HaloModelsTests.ShippingModelRelocationTests/preservesAClaimedStageWithAnUnsafePayload()",
        "HaloModelsTests.ShippingModelRelocationTests/retiresAnEmptyStageAfterThePublisherDies()",
        "HaloModelsTests.ShippingModelRelocationTests/competingInstallIsNeverReplacedAndRemainsUnchangedOnRetry()",
        "HaloModelsTests.ShippingModelRelocationTests/refusesLinkedLegacyLeafWithoutTouchingTarget()",
        "HaloModelsTests.ShippingModelRelocationTests/refusesAnExistingHardlinkedDestinationWithoutRefreshingItsStamp()",
        "HaloModelsTests.ShippingModelRelocationTests/refusesIdenticalAndNestedRootsIncludingFilesystemAliases()",
    ),
    "relocation": (
        "HaloDataTests.ShippingRelocationTests/sharedLeaseBlocksInventoryAndCannotBeTakenDuringStaging()",
        "HaloDataTests.ShippingRelocationTests/participatingOpenAndUnlockRefuseAnIndependentExclusiveHolder()",
        "HaloDataTests.ShippingRelocationTests/participatingStoreRetainsItsLeaseWhileAJournalIsOpen()",
        "HaloDataTests.ShippingRelocationTests/participatingFailuresReleaseTheLeaseForRetry()",
        "HaloDataTests.ShippingRelocationTests/participatingStoreRequiresAnExistingUnlinkedRoot()",
        "HaloDataTests.ShippingRelocationTests/participatingStoreDestructionReleasesTheLease()",
        "HaloDataTests.ShippingRelocationTests/deferredSQLiteCloseRetainsLeaseUntilTheLastStatementFinalizes()",
        "HaloDataTests.ShippingRelocationTests/snapshotKeepsCommittedWALRowsWithoutChangingSource()",
        "HaloDataTests.ShippingRelocationTests/retriesAPrivateStageAfterTheCopyingProcessDies()",
        "HaloDataTests.ShippingRelocationTests/recognizesReadyAfterThePublishingProcessDies()",
        "HaloDataTests.ShippingRelocationTests/resumesExactPrecommitPlacementAfterTheMovingChildDies()",
        "HaloDataTests.ShippingRelocationTests/activationRefusesKeysAssembledAcrossGenerations()",
        "HaloDataTests.ShippingRelocationTests/activationRefusesUnavailableAndStaleAuthorityBeforeSourceAccess()",
        "HaloDataTests.ShippingRelocationTests/committedReceiptRecognizesAPFSObjectsAfterDeviceRenumbering()",
        "HaloDataTests.ShippingRelocationTests/activationPinsTheLastCompleteGenerationThroughReceiptBarriers()",
        "HaloDataTests.ShippingRelocationTests/committedWriterKeepsReceiptAndLibraryLeasesThroughOpen()",
        "HaloDataTests.ShippingRelocationTests/committedWriterRefusesMissingOrForeignReceiptWithoutWriting()",
        "HaloDataTests.ShippingRelocationTests/committedWriterRefusesReplacedLibraryOrDatabaseAtTheLastBarrier()",
        "HaloDataTests.ShippingRelocationTests/committedWriterRefusesUnsafeLeavesAndDenialsWithoutWriting()",
        "HaloDataTests.ShippingRelocationTests/activationRestartsAtTemporaryAndPublishedReceiptCheckpoints()",
        "HaloDataTests.ShippingRelocationTests/activationStopsOnReceiptSyncErrorsAndRechecksPublishedBarriersWithoutSource()",
        "HaloDataTests.ShippingRelocationTests/activationPreservesForeignReceiptsAndRefusesSubstitutedDestinations()",
        "HaloDataTests.ShippingRelocationTests/placementPreservesAnIncompleteFirstJournalFrameOnlyWithIndependentPairEvidence()",
        "HaloDataTests.ShippingRelocationTests/precommitPlacementRejectsWrongKeysAndConflictingNames()",
        "HaloDataTests.ShippingRelocationTests/precommitPlacementStopsAtEachFailedSyncAndResumesInOrder()",
        "HaloDataTests.ShippingRelocationTests/privatePlacementPreservesAFinalCreatedBeforeRename()",
        "HaloDataTests.ShippingRelocationTests/recognizesANormallyPublishedReadyOnlyWhileAllThreeLeasesAreHeld()",
        "HaloDataTests.ShippingRelocationTests/rejectsForeignUnsealedOrSubstitutedReadyWithoutTouchingIt()",
        "HaloDataTests.ShippingRelocationTests/refusesChangedReadyCiphertextAndSourceWALAfterReinventory()",
        "HaloDataTests.ShippingRelocationTests/rejectsForeignBusyAndActivePrivateDestinations()",
        "HaloDataTests.ShippingRelocationTests/preservesAnAmbiguousInterruptedPrivateStage()",
        "HaloDataTests.ShippingRelocationTests/refusesToSweepAReplacedCopiedDatabaseOnRetry()",
        "HaloDataTests.ShippingRelocationTests/privatePublicationPreservesAReadyDestinationCreatedDuringCopy()",
        "HaloDataTests.ShippingRelocationTests/refusesReplacementAfterSourceInventory()",
        "HaloDataTests.ShippingRelocationTests/stagesCompletedAndInterruptedAudioAndRecoversTheStagedCopy()",
        "HaloDataTests.ShippingRelocationTests/refusesAudioReplacementBeforeCopyAndInventoryChangesAfterCopy()",
        "HaloDataTests.ShippingRelocationTests/verifiesRecordingBackupExclusionsOnThePrivateStage()",
        "HaloDataTests.ShippingRelocationTests/refusesAudioFolderReplacementAndNewFolderAfterCopy()",
        "HaloDataTests.ShippingRelocationTests/preservesAbsentAudioAndRefusesUnsafeRecordingPaths()",
        "HaloDataTests.ShippingRelocationTests/refusesWALAdvanceAfterCopy()",
        "HaloDataTests.ShippingRelocationTests/refusesNewOptionalSourceFileAfterCopy()",
        "HaloDataTests.ShippingRelocationTests/interruptionAfterEnvelopeCopyCleansStageAndAllowsRetry()",
        "HaloDataTests.ShippingRelocationTests/wrongKeyLeavesNoStagedDatabase()",
        "HaloDataTests.ShippingRelocationTests/snapshotAcceptsOlderRegisteredPrefixWithoutMigratingIt()",
        "HaloDataTests.ShippingRelocationTests/refusesDisabledSearchSecureDelete()",
        "HaloDataTests.ShippingRelocationTests/refusesSearchIndexMissingItsContentRow()",
        "HaloDataTests.ShippingRelocationTests/refusesSearchIndexMissingSyncTrigger()",
        "HaloDataTests.ShippingRelocationTests/refusesSearchIndexWithDifferentContentBinding()",
        "HaloDataTests.ShippingRelocationTests/refusesFutureMigration()",
        "HaloDataTests.ShippingRelocationTests/refusesFutureMigrationCommittedOnlyInWAL()",
        "HaloDataTests.ShippingRelocationTests/refusesGapInMigrationHistory()",
        "HaloDataTests.ShippingRelocationTests/refusesReorderedMigrationHistory()",
        "HaloDataTests.ShippingRelocationTests/refusesEmptyMigrationHistory()",
        "HaloDataTests.ShippingRelocationTests/inventoriesAudioAndRecoveryWithWALWhileSkippingTransientFiles()",
        "HaloDataTests.ShippingRelocationTests/ignoresDebugLibraryWhenProductionIsAbsent()",
        "HaloDataTests.ShippingRelocationTests/refusesIncompleteProductionLibrary()",
        "HaloDataTests.ShippingRelocationTests/refusesSymlinkedProductionComponents()",
        "HaloDataTests.ShippingRelocationTests/refusesUnexpectedLibraryAndJournalNames()",
        "HaloDataTests.ShippingRelocationTests/refusesNonregularAndLinkedItems()",
        "HaloDataTests.ShippingRelocationTests/databaseAndRecoveryCopiesUseTheInventoriedDirectoryAfterRename()",
    ),
    "peers": (
        "HaloCoreTests.PeerSigningPolicyTests/rejectsMalformedTeam(_:)",
        "HaloCoreTests.PeerSigningPolicyTests/pinsDeveloperIDApplicationChainTeamAndExactPeerIdentifiers()",
        "HaloCoreTests.PeerSigningPolicyTests/refusesUntrustedPingPeer(checkOnClient:)",
        "HaloCoreTests.PeerSigningPolicyTests/delayedPingCallbacksLeaveReplacementIntact()",
        "HaloCoreTests.PeerSigningPolicyTests/rejectsWrongIdentifierWithOtherIdentityHeldFixed(peer:)",
        "HaloCoreTests.PeerSigningPolicyTests/admitsMatchingIdentifierBeforePing()",
        "HaloCoreTests.SpeechServiceClientTests/refusesUntrustedSpeechPeerOnEachConnection(checkOnClient:)",
        "HaloCoreTests.LLMPeerAdmissionTests/refusesUntrustedLLMPeerOnReconnect(checkOnClient:)",
        "HaloCoreTests.LLMPeerAdmissionTests/delayedInterruptionLeavesReplacementAndItsGuardIntact()",
        *(f"{bundle}.{case}" for bundle, selected in XCODE_PEER_CASES.items() for case in selected),
    ),
    "peer-boundary": (
        "test_release_peer_boundary.PeerBoundaryTests.test_distribution_module_removes_development_constructors",
        "test_release_peer_boundary.PeerBoundaryTests.test_export_and_runtime_require_the_same_halo_peer_identities",
    ),
    "stage-pins": (
        "test_release_fixtures.ReleaseStagePinsTests.test_downloads_then_reuses_a_verified_archive",
        "test_release_fixtures.ReleaseStagePinsTests.test_refuses_symlinked_ancestor_before_fetch",
        "test_release_fixtures.ReleaseStagePinsTests.test_refuses_matching_and_dangling_leaf_symlinks_before_fetch",
        "test_release_fixtures.ReleaseStagePinsTests.test_refuses_parent_redirect_during_fetch_and_cleans_original_directory",
        "test_release_fixtures.ReleaseStagePinsTests.test_refuses_a_corrupt_cached_archive_without_fetching",
        "test_release_fixtures.ReleaseStagePinsTests.test_discards_a_download_that_fails_verification",
    ),
    "offline": (
        "test_release_fixtures.OfflinePreflightTests.test_extracted_cache_must_match_pinned_archive",
        "test_release_fixtures.OfflinePreflightTests.test_extracted_cache_rejects_changed_execute_bits",
        "test_release_fixtures.OfflinePreflightTests.test_extracted_cache_rejects_symlinked_root",
        "test_release_fixtures.OfflinePreflightTests.test_offline_sandbox_denies_network_before_reading_source",
        "test_release_fixtures.OfflinePreflightTests.test_offline_make_ignores_caller_tool_and_git_overrides",
        "test_release_fixtures.OfflinePreflightTests.test_offline_sandbox_does_not_receive_unlisted_caller_variables",
        "test_release_fixtures.OfflinePreflightTests.test_offline_subprocess_cannot_write_shared_inputs",
        "test_release_fixtures.OfflinePreflightTests.test_offline_updater_is_present_only_in_the_staged_info",
        "test_release_fixtures.OfflinePreflightTests.test_verify_cache_rejects_malformed_workspace_state",
        "test_release_fixtures.OfflinePreflightTests.test_verify_cache_rejects_checkout_bytes_hidden_from_git_status",
        "test_release_fixtures.OfflinePreflightTests.test_private_cache_rebases_checkout_objects_without_editing_seed",
        "test_release_fixtures.OfflinePreflightTests.test_cache_refuses_redirected_root_and_intermediate_directories",
        "test_release_fixtures.OfflinePreflightTests.test_missing_cache",
        "test_release_fixtures.OfflinePreflightTests.test_corrupt_cache",
        "test_release_fixtures.OfflinePreflightTests.test_changed_lock",
        "test_release_fixtures.OfflinePreflightTests.test_offline_make_rejects_missing_archive",
        "test_release_fixtures.OfflinePreflightTests.test_offline_make_rejects_corrupt_archive",
        "test_release_fixtures.OfflinePreflightTests.test_offline_make_rejects_changed_lock",
        "test_release_fixtures.OfflinePreflightTests.test_wrong_build",
        "test_release_fixtures.OfflinePreflightTests.test_offline_rejects_positive_build_different_from_distribution_settings",
        "test_release_fixtures.OfflinePreflightTests.test_live_modes_cannot_pass_on_offline_evidence",
    ),
    "export": (
        "test_release_fixtures.ExportTests.test_export_identity_and_layout_pass",
        "test_release_fixtures.ExportTests.test_codesign_reads_the_requirement_as_text_not_a_file",
        "test_release_fixtures.ExportTests.test_local_release_check_accepts_only_the_signed_release_lane",
        "test_release_fixtures.ExportTests.test_local_release_check_requires_the_notices_inside_the_app",
        "test_release_fixtures.ExportTests.test_shipping_rejects_missing_wrong_type_and_unexpected_updater_metadata",
        "test_release_fixtures.ExportTests.test_shipping_rejects_offline_fixture_trust_as_expected_input",
        "test_release_fixtures.ExportTests.test_plain_and_offline_profiles_keep_their_distinct_metadata",
        "test_release_fixtures.ExportTests.test_rejects_ad_hoc_and_wrong_team",
        "test_release_fixtures.ExportTests.test_rejects_inconsistent_xpc_team_metadata",
        "test_release_fixtures.ExportTests.test_rejects_forbidden_entitlements_on_every_slice",
        "test_release_fixtures.ExportTests.test_rejects_missing_helper_and_wrong_architecture",
        "test_release_fixtures.ExportTests.test_export_checks_real_payload_inventory",
        "test_release_fixtures.ExportTests.test_export_requires_built_payload_resources",
        "test_release_fixtures.ExportTests.test_export_requires_canonical_bundled_notices",
        "test_release_fixtures.ExportTests.test_export_requires_the_pinned_sparkle_notice",
        "test_release_fixtures.ExportTests.test_make_export_verify_uses_candidate_directory_and_independent_inputs",
        "test_release_fixtures.ExportTests.test_make_archive_and_export_require_authorized_preflight",
    ),
    "notices": (
        "test_release_fixtures.ExportTests.test_export_requires_canonical_bundled_notices",
        "test_release_fixtures.ExportTests.test_export_requires_the_pinned_sparkle_notice",
    ),
    "package": (
        "test_release_fixtures.PackageTests.test_make_targets_require_explicit_candidate_directory",
        "test_release_fixtures.PackageTests.test_notary_commands_refuse_before_running_packaging_tools",
        "test_release_fixtures.PackageTests.test_local_verify_refuses_redirected_candidate_directory",
        "test_release_fixtures.PackageTests.test_package_writers_refuse_shared_or_replaced_candidate_root",
        "test_release_fixtures.PackageTests.test_readback_refuses_scratch_inside_candidate",
        "test_release_fixtures.PackageTests.test_local_verify_dispatches_without_notary_authorization",
        "test_release_fixtures.PackageTests.test_make_local_verify_refuses_reservation_mismatches_before_mount",
        "test_release_fixtures.PackageTests.test_two_notarizations_and_final_stapled_digest",
        "test_release_fixtures.PackageTests.test_local_release_packages_the_release_lane_and_resumes_without_resubmitting_the_app",
        "test_release_fixtures.PackageTests.test_local_release_requires_credentials_and_a_version",
        "test_release_fixtures.PackageTests.test_local_signature_checks_without_notary_or_feed_inputs",
        "test_release_fixtures.PackageTests.test_sign_only_preserves_an_existing_output_directory",
        "test_release_fixtures.PackageTests.test_sign_only_rejects_an_empty_or_nested_output",
        "test_release_fixtures.PackageTests.test_app_retry_finishes_same_stapled_bundle_after_receipt_interruption",
        "test_release_fixtures.PackageTests.test_app_retry_refuses_same_bytes_from_another_bundle",
        "test_release_fixtures.PackageTests.test_app_retry_uses_staged_bundle_if_install_was_interrupted",
        "test_release_fixtures.PackageTests.test_app_failed_staple_validation_preserves_original_export",
        "test_release_fixtures.PackageTests.test_rejected_or_unavailable_notary_stops_before_stapling",
        "test_release_fixtures.PackageTests.test_notary_log_for_different_bytes_prevents_stapling",
        "test_release_fixtures.PackageTests.test_missing_ticket_prevents_receipt",
        "test_release_fixtures.PackageTests.test_mounted_readback_mismatch_prevents_receipt",
        "test_release_fixtures.PackageTests.test_verify_rejects_self_consistent_legal_bytes_not_in_candidate_commit",
        "test_release_fixtures.PackageTests.test_verify_rejects_changed_dmg_without_renotarizing",
        "test_release_fixtures.PackageTests.test_native_image_retry_finishes_the_same_verified_bytes",
        "test_release_fixtures.PackageTests.test_retry_refuses_an_existing_image_from_another_candidate",
        "test_release_fixtures.PackageTests.test_native_readback_rejects_bytes_changed_in_the_image_stage",
        "test_release_fixtures.PackageTests.test_native_readback_ejects_a_volume_that_is_still_in_use",
        "test_release_fixtures.PackageTests.test_native_readback_names_a_volume_it_cannot_eject",
    ),
    "acceptance": (
        "test_release_fixtures.AcceptanceTests.test_dispatches_each_case_to_its_own_stub",
        "test_release_fixtures.AcceptanceTests.test_rejects_unknown_case_even_if_a_driver_is_registered",
        "test_release_fixtures.AcceptanceTests.test_missing_prerequisite_stops_before_driver_runs",
        "test_release_fixtures.AcceptanceTests.test_rejects_incomplete_failed_and_cross_case_receipts",
        "test_release_fixtures.AcceptanceTests.test_make_entry_point_refuses_live_cases_and_unknown_selectors",
    ),
    "approval": (
        "test_release_fixtures.ApprovalTests.test_complete_candidate_checks_both_gates_without_writes",
        "test_release_fixtures.ApprovalTests.test_selectors_do_not_substitute_for_full_verification",
        "test_release_fixtures.ApprovalTests.test_missing_or_replaced_evidence_is_refused",
        "test_release_fixtures.ApprovalTests.test_rejects_receipt_for_different_candidate_even_with_matching_evidence_digest",
        "test_release_fixtures.ApprovalTests.test_rejects_approval_for_different_source",
        "test_release_fixtures.ApprovalTests.test_rejects_changed_candidate_bytes_or_embedded_trust",
        "test_release_fixtures.ApprovalTests.test_rejects_mismatched_mounted_legal_hashes",
        "test_release_fixtures.ApprovalTests.test_synthetic_receipts_do_not_pass_as_live_approval",
    ),
    "feed": (
        "test_release_feed.FeedTests.test_emits_candidate_and_preserves_older_item_without_reusing_feed_signature",
        "test_release_feed.FeedTests.test_rejects_same_size_dmg_change",
        "test_release_feed.FeedTests.test_rejects_changed_previous_feed",
        "test_release_feed.FeedTests.test_rejects_build_not_above_prior_feed",
        "test_release_feed.FeedTests.test_rejects_reusing_an_existing_tag_at_a_new_build",
        "test_release_feed.FeedTests.test_rejects_nonimmutable_candidate_url",
        "test_release_feed.FeedTests.test_first_candidate_requires_explicit_absence_and_fixture_mode",
        "test_release_feed.FeedTests.test_pinned_sparkle_verifies_exact_fixture_feed_and_enclosure",
    ),
    "published": (
        "test_release_fixtures.PublishedTests.test_exact_readback_passes_without_writes",
        "test_release_fixtures.PublishedTests.test_refuses_changed_served_bytes",
        "test_release_fixtures.PublishedTests.test_refuses_wrong_client_metadata",
        "test_release_fixtures.PublishedTests.test_refuses_malformed_feed_url_even_when_approved_metadata_and_route_match",
        "test_release_fixtures.PublishedTests.test_refuses_wrong_or_duplicate_eligibility_even_when_hashes_match",
        "test_release_fixtures.PublishedTests.test_refuses_newer_or_noncanonical_history_even_when_hashes_match",
        "test_release_fixtures.PublishedTests.test_refuses_noncanonical_enclosure_even_when_hashes_and_route_match",
        "test_release_fixtures.PublishedTests.test_refuses_ambiguous_candidate_or_enclosure_even_when_hashes_match",
        "test_release_fixtures.PublishedTests.test_refuses_unavailable_or_wrong_url_readback",
        "test_release_fixtures.PublishedTests.test_requires_both_approvals_before_using_readback",
        "test_release_fixtures.PublishedTests.test_refuses_live_readback_without_authorized_provider",
    ),
    "promotion": (
        "test_release_fixtures.PromotionTests.test_fresh_approved_candidate_passes_read_only_admission",
        "test_release_fixtures.PromotionTests.test_refuses_pr_nightly_unprotected_and_unapproved_entries",
        "test_release_fixtures.PromotionTests.test_refuses_changed_commit_or_candidate_bytes",
        "test_release_fixtures.PromotionTests.test_refuses_stale_generation_or_watermark_and_nonincreasing_build",
        "test_release_fixtures.PromotionTests.test_refuses_live_promotion_even_with_complete_fixture",
        "test_release_fixtures.PromotionTests.test_requires_explicit_generation_and_canonical_watermark",
        "test_release_fixtures.PromotionTests.test_runs_local_promotion_transaction_without_changing_fixture_files",
        "test_release_fixtures.PromotionTests.test_refuses_ineligible_approved_feed_before_mutating_store",
        "test_release_fixtures.PromotionTests.test_promotes_bound_asset_before_feed_and_keeps_same_tag_immutable",
        "test_release_fixtures.PromotionTests.test_bad_asset_readback_leaves_old_feed_and_allows_exact_retry",
        "test_release_fixtures.PromotionTests.test_compares_state_after_entering_promotion_lock",
        "test_release_fixtures.PromotionTests.test_feed_compare_and_swap_refuses_a_changed_generation",
        "test_release_fixtures.PromotionTests.test_bad_feed_readback_restores_prior_bytes_without_lowering_watermark",
        "test_release_fixtures.PromotionTests.test_failed_feed_readback_does_not_undo_newer_generation",
        "test_release_fixtures.PromotionTests.test_existing_generation_requires_prior_feed_snapshot_for_transaction",
        "test_release_fixtures.PromotionTests.test_rejects_substituted_prior_bytes_under_lock_before_any_mutation",
        "test_release_fixtures.PromotionTests.test_requires_canonical_prior_digest_only_for_an_existing_generation",
    ),
    "inputs": (
        "test_release_fixtures.ReleaseInputTests.test_plan_reserves_once_and_reuses_exact_bundle_and_feed_inputs",
        "test_release_fixtures.ReleaseInputTests.test_offline_archive_uses_reserved_nondefault_bundle_settings",
        "test_release_fixtures.ReleaseInputTests.test_offline_refuses_plan_that_does_not_match_requested_reservation",
        "test_release_fixtures.ReleaseInputTests.test_plan_refuses_retag_and_stale_build_without_emitting_candidate",
        "test_release_fixtures.ReleaseInputTests.test_plan_requires_fixture_mode_and_explicit_ledger_and_watermark",
        "test_release_fixtures.ReleaseInputTests.test_rejects_malformed_release_inputs",
        "test_release_fixtures.ReleaseInputTests.test_exact_retry_keeps_the_persisted_reservation",
        "test_release_fixtures.ReleaseInputTests.test_rejects_retags_and_stale_counters",
        "test_release_fixtures.ReleaseInputTests.test_rejects_mismatched_or_missing_bundle_metadata",
        "test_release_fixtures.ReleaseInputTests.test_rejects_mismatched_update_metadata",
        "test_release_fixtures.ReleaseInputTests.test_rejects_mismatched_source_or_artifact_receipts",
    ),
    "update-policy": tuple(f"HaloCoreTests.UpdatePolicyTests/{case}" for case in UPDATE_POLICY_CASES),
    "rehearsal": (
        "test_release_rehearsal.NoticesTests.test_each_shipping_pin_and_vendored_source_appears_once",
        "test_release_rehearsal.NoticesTests.test_release_lane_notices_leave_out_what_only_distribution_links",
        "test_release_rehearsal.NoticesTests.test_notice_files_and_nested_licenses_travel_with_their_pin",
        "test_release_rehearsal.NoticesTests.test_a_checkout_at_another_revision_fails_closed",
        "test_release_rehearsal.NoticesTests.test_default_checkouts_are_the_ones_for_the_current_lock",
        "test_release_rehearsal.NoticesTests.test_bundled_notices_lint_names_every_stale_entry",
        "test_release_rehearsal.NoticesTests.test_missing_license_fails_closed",
        "test_release_rehearsal.NoticesTests.test_missing_vendored_license_fails_closed",
        "test_release_rehearsal.UnsignedImageTests.test_image_holds_app_notices_and_applications_link_and_is_not_promotable",
        "test_release_rehearsal.UnsignedImageTests.test_refuses_existing_output_and_wrong_inputs",
    ),
    "keychain": (
        "test_release_keychain.DisposableKeychainTests.test_create_imports_one_identity_privately_and_delete_removes_it",
        "test_release_keychain.DisposableKeychainTests.test_notary_profile_is_stored_in_the_disposable_keychain_only",
        "test_release_keychain.DisposableKeychainTests.test_refusals_leave_nothing_behind",
        "test_release_keychain.DisposableKeychainTests.test_an_existing_directory_is_never_reused_or_removed",
    ),
}


def suite_problems(suite, results):
    if suite not in SUITES:
        return [f"unknown suite: {suite}"]
    return [
        f"{case}: {results.get(case, 'missing')}"
        for case in SUITES[suite]
        if results.get(case) != "passed"
    ]


class FixtureResult(unittest.TextTestResult):
    def __init__(self, *args):
        super().__init__(*args)
        self.passed = {}

    def addSuccess(self, test):
        super().addSuccess(test)
        self.passed[test.id()] = "passed"

    def statuses(self):
        return {
            **self.passed,
            **{test.id(): "skipped" for test, _ in self.skipped},
            **{test.id(): "failed" for test, _ in self.failures + self.errors},
        }


def cases(suite):
    for test in suite:
        if isinstance(test, unittest.TestSuite):
            yield from cases(test)
        else:
            yield test


def run_peers():
    selected = "|".join(case.split("/", 1)[1].split("(", 1)[0] for case in SUITES["peers"]
                        if case.startswith("HaloCoreTests."))
    return package_peer_statuses(run_package_tests("HaloCore", selected))


def run_relocation():
    records = run_package_tests("HaloData", "ShippingRelocationTests")
    return package_statuses(records, SUITES["relocation"], lambda _: set())


def run_update_policy():
    records = run_package_tests("HaloCore", "UpdatePolicyTests")
    return package_statuses(records, SUITES["update-policy"],
                            lambda key: UPDATE_POLICY_ARMS.get(key.split("/", 1)[1], set()))


def run_model_relocation():
    records = run_package_tests("HaloModels", "ShippingModelRelocationTests")
    return package_statuses(records, SUITES["models"], lambda _: set())


def run_package_tests(package, selected):
    with tempfile.TemporaryDirectory(prefix="halo-release-tests-") as folder:
        stream = Path(folder).resolve() / "results.jsonl"
        # SwiftPM cannot nest its manifest sandbox inside the network fence.
        subprocess.run(["/usr/bin/sandbox-exec", "-p", "(version 1) (allow default) (deny network*)",
                        "/usr/bin/swift", "test", "--disable-sandbox", "--disable-automatic-resolution", "--jobs", "6",
                        "--package-path", f"Packages/{package}", "--filter", selected,
                        "--event-stream-output-path", str(stream)], check=True)
        with stream.open(encoding="utf-8") as records:
            return [json.loads(record) for record in records]


def expected_arms(identifier):
    if identifier in PACKAGE_ONLY_CASES:
        return PACKAGE_ONLY_CASES[identifier]
    return BOOL_ARMS if identifier.endswith(("(checkOnClient:)", "(retire:)")) else set()


def complete_arms(actual, expected):
    return len(actual) == len(expected) and set(actual) == expected


def package_peer_statuses(records):
    return package_statuses(records, {key for key in SUITES["peers"] if key.startswith("HaloCoreTests.")},
                            lambda key: expected_arms(key.removeprefix("HaloCoreTests.")))


def package_statuses(records, required, arms_for):
    observed = {}
    for record in records:
        if record["version"] != 0:
            raise ValueError("unsupported Swift Testing event stream version")
        if record["kind"] != "event":
            continue
        event = record["payload"]
        key = "/".join(event.get("testID", "").split("/")[:2])
        if key not in required:
            continue
        entry = observed.setdefault(key, {"ends": [], "arms": [], "problem": False})
        kind = event["kind"]
        if kind == "testEnded":
            entry["ends"].append([message.get("symbol") for message in event["messages"]])
        elif kind == "testCaseEnded":
            entry["arms"].append(event["_testCase"]["displayName"])
        elif kind in ("issueRecorded", "testSkipped", "testCaseSkipped"):
            entry["problem"] = True
    # Swift Testing v0 has no pass message at the argument level. Require exact
    # argument completions, one parent pass, no issue or skip, and a successful exit.
    return {
        key: "passed" if not entry["problem"] and entry["ends"] == [["pass"]]
        and complete_arms(entry["arms"], arms_for(key)) else "failed"
        for key, entry in observed.items()
    }


def hosted_peer_statuses(report):
    return hosted_case_statuses(report, XCODE_PEER_CASES, expected_arms, ("checkOnClient: ", "retire: "))


def hosted_location_statuses(report):
    return hosted_case_statuses(report, XCODE_LOCATION_CASES, HOSTED_LOCATION_CASES.__getitem__,
                                ("denial: ",))


def hosted_case_statuses(report, cases_by_bundle, arms_for, argument_prefixes):
    statuses = {}

    def passed(node):
        return node.get("result") == "Passed" and all(passed(child) for child in node.get("children", []))

    def argument_name(child):
        name = child["name"]
        for prefix in argument_prefixes:
            name = name.removeprefix(prefix)
        return name

    for plan in report.get("testNodes", []):
        for bundle in plan.get("children", []):
            name = bundle.get("name")
            if name not in cases_by_bundle or bundle.get("nodeType") != "Unit test bundle":
                continue
            for suite in bundle.get("children", []):
                for case in suite.get("children", []):
                    identifier = case.get("nodeIdentifier")
                    if identifier in cases_by_bundle[name] and case.get("nodeType") == "Test Case":
                        key = f"{name}.{identifier}"
                        children = case.get("children", [])
                        arms = [argument_name(child) for child in children if child.get("nodeType") == "Arguments"]
                        valid = (key not in statuses and passed(case) and len(arms) == len(children)
                                 and complete_arms(arms, arms_for(identifier)))
                        statuses[key] = "passed" if valid else "failed"
    return statuses


def main(suite):
    if suite not in SUITES:
        print(f"release-fixtures: unknown suite: {suite}", file=sys.stderr)
        return 2
    if suite == "peers":
        hosted_result = os.environ.get("PEER_HOSTED_XCRESULT")
        if not hosted_result:
            print("release-fixtures: set PEER_HOSTED_XCRESULT to the filtered Xcode peer result bundle",
                  file=sys.stderr)
            return 1
        try:
            statuses = {**verify_hosted(Path(hosted_result)), **run_peers()}
        except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError) as error:
            print(f"release-fixtures: peer suite failed: {error}", file=sys.stderr)
            return 1
        successful = all(status == "passed" for status in statuses.values())
    elif suite in ("location", "relocation", "models", "update-policy"):
        runners = {"location": run_location, "relocation": run_relocation, "models": run_model_relocation,
                   "update-policy": run_update_policy}
        try:
            statuses = runners[suite]()
        except (OSError, subprocess.CalledProcessError, ValueError, KeyError, TypeError) as error:
            print(f"release-fixtures: {suite} suite failed: {error}", file=sys.stderr)
            return 1
        successful = all(status == "passed" for status in statuses.values())
    else:
        discovered = unittest.defaultTestLoader.discover(
            str(Path(__file__).resolve().parent), pattern="test_release_*.py"
        )
        selected = unittest.TestSuite(test for test in cases(discovered) if test.id() in SUITES[suite])
        result = cast(FixtureResult, unittest.TextTestRunner(resultclass=FixtureResult).run(selected))
        statuses, successful = result.statuses(), result.wasSuccessful()
    problems = suite_problems(suite, statuses)
    for problem in problems:
        print(f"release-fixtures: {problem}", file=sys.stderr)
    if problems or not successful:
        return 1
    print(f"ok release-fixtures: {suite}", flush=True)
    return 0


def clean_source():
    if subprocess.check_output(["git", "status", "--porcelain"], text=True):
        raise ValueError("hosted peer evidence requires a clean source checkout")
    return subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()


def hosted_report(result):
    return subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results", "tests",
                                    "--path", str(result)], text=True)


def hosted_binding(info, report):
    # Bind the unique result root recorded by Xcode as well as the parsed outcomes.
    return hashlib.sha256(info + b"\0" + report.encode()).hexdigest()


def hosted_receipt_path(result):
    return result.with_suffix(".peer-receipt.json")


HOSTED_PRODUCTS = Path("DerivedData/Build/Products")
HOSTED_APP = Path("Debug/Halo.app")
HOSTED_BUNDLE = Path("Contents/PlugIns/HaloAppTests.xctest")
ENGINE_BUNDLE = Path("Debug/HaloLLMEngineTests.xctest")
XCODE_PEER_FILTERS = tuple(dict.fromkeys(f"{bundle}/{case.split('/', 1)[0]}"
                                         for bundle, cases in XCODE_PEER_CASES.items() for case in cases))
XCODE_LOCATION_FILTERS = tuple(dict.fromkeys(f"HaloAppTests/{case.split('/', 1)[0]}"
                                            for case in HOSTED_LOCATION_CASES))


def hosted_products(stage):
    from release_package import app_fingerprint, sha256

    products = stage / HOSTED_PRODUCTS
    plans = list(products.glob("Halo_*.xctestrun"))
    if len(plans) != 1 or plans[0].is_symlink():
        raise ValueError("expected one generated Halo test plan")
    plan = plans[0]
    config = plistlib.loads(plan.read_bytes())
    version = config.get("__xctestrun_metadata__", {}).get("FormatVersion")
    if version == 1:
        targets = [config.get(name, {}) for name in XCODE_PEER_CASES]
    elif version == 2:
        targets = [target for item in config["TestConfigurations"] for target in item["TestTargets"]]
    else:
        raise ValueError("unsupported hosted test plan format")
    app_targets = [target for target in targets if target.get("BlueprintName") == "HaloAppTests"]
    engine_targets = [target for target in targets if target.get("BlueprintName") == "HaloLLMEngineTests"]
    if len(app_targets) != 1 or not (
        app_targets[0].get("IsAppHostedTestBundle") is True
        and app_targets[0].get("TestHostPath") == f"__TESTROOT__/{HOSTED_APP}"
        and app_targets[0].get("TestBundlePath") == f"__TESTHOST__/{HOSTED_BUNDLE}"
    ):
        raise ValueError("test plan does not select the built HaloAppTests host and bundle")
    if len(engine_targets) != 1 or not (
        not engine_targets[0].get("IsAppHostedTestBundle")
        and engine_targets[0].get("TestHostPath") == "__PLATFORMS__/MacOSX.platform/Developer/Library/Xcode/Agents/xctest"
        and engine_targets[0].get("TestBundlePath") == f"__TESTROOT__/{ENGINE_BUNDLE}"
    ):
        raise ValueError("test plan does not select the built HaloLLMEngineTests bundle")
    app = products / HOSTED_APP
    compiler = stage / "DerivedData/mlx-Debug-build-for-testing.json"
    return {"mlx_sha256": sha256(compiler), "plan": str(plan.relative_to(stage)), "plan_sha256": sha256(plan),
            "host_sha256": app_fingerprint(app), "test_bundle_sha256": app_fingerprint(app / HOSTED_BUNDLE),
            "engine_bundle_sha256": app_fingerprint(products / ENGINE_BUNDLE)}


def build_hosted(stage):
    if os.environ.get("XCODE_XCCONFIG_FILE"):
        raise ValueError("unset XCODE_XCCONFIG_FILE before building peer evidence")
    commit = clean_source()
    stage.mkdir()
    subprocess.run(["make", "generate"], check=True)
    derived = str(stage / "DerivedData")
    subprocess.run([sys.executable, "-I", "-B", "Scripts/prepare-mlx-build.py", "build-for-testing", "Debug", derived,
                    "-project", "Halo.xcodeproj", "-scheme", "Halo", "-configuration", "Debug",
                    "-destination", "platform=macOS,arch=arm64", "-derivedDataPath", derived,
                    "-packageAuthorizationProvider", "netrc", "-jobs", "2",
                    "CODE_SIGN_IDENTITY=-", "CODE_SIGN_STYLE=Manual"], check=True)
    products = hosted_products(stage)
    if clean_source() != commit:
        raise ValueError("source changed during the hosted peer build")
    with (stage / "build-receipt.json").open("x") as stream:
        json.dump({"commit": commit, "products": products}, stream, sort_keys=True)


def verify_hosted_build(stage, commit):
    path = stage / "build-receipt.json"
    if not path.is_file():
        raise ValueError("missing hosted peer build receipt")
    raw = path.read_bytes()
    receipt = json.loads(raw)
    if receipt.get("commit") != commit:
        raise ValueError("hosted peer build is not for the current commit")
    products = hosted_products(stage)
    if products != receipt.get("products"):
        raise ValueError("hosted peer products do not match their build receipt")
    return stage / products["plan"], hashlib.sha256(raw).hexdigest()


def complete_hosted_report(report):
    statuses = hosted_peer_statuses(json.loads(report))
    if any(statuses.get(f"{bundle}.{case}") != "passed"
           for bundle, cases in XCODE_PEER_CASES.items() for case in cases):
        raise ValueError("hosted peer report is missing passing cases or arguments")
    return statuses


def run_hosted_selection(plan, result, filters):
    # Use the shared hosted window lock without invoking make test, which can rebuild.
    subprocess.run(["/usr/bin/lockf", "-k", "-t", os.environ.get("HALO_LOCK_WAIT", "420"),
                    "/tmp/halo-hermes-snapshots.lock", "/usr/bin/xcrun", "xcodebuild", "test-without-building",
                    "-xctestrun", str(plan), "-destination", "platform=macOS,arch=arm64",
                    "-resultBundlePath", str(result), "-parallel-testing-enabled", "NO",
                    *(f"-only-testing:{selected}" for selected in filters)], check=True)


def run_location():
    path = os.environ.get("LOCATION_HOSTED_XCRESULT")
    if not path:
        raise ValueError("set LOCATION_HOSTED_XCRESULT to an unused .xcresult path in the hosted build stage")
    result = Path(path).absolute()
    if result.suffix != ".xcresult" or result.exists() or result.is_symlink():
        raise ValueError("hosted location run needs an unused .xcresult path")
    if os.environ.get("XCODE_XCCONFIG_FILE"):
        raise ValueError("unset XCODE_XCCONFIG_FILE before running location evidence")
    commit = clean_source()
    plan, build_digest = verify_hosted_build(result.parent, commit)
    run_hosted_selection(plan, result, XCODE_LOCATION_FILTERS)
    if clean_source() != commit or verify_hosted_build(result.parent, commit) != (plan, build_digest):
        raise ValueError("source or build receipt changed during the hosted location run")
    return hosted_location_statuses(json.loads(hosted_report(result)))


def run_hosted(result):
    if result.exists() or hosted_receipt_path(result).exists():
        raise ValueError("hosted peer run needs an unused result path")
    if os.environ.get("XCODE_XCCONFIG_FILE"):
        raise ValueError("unset XCODE_XCCONFIG_FILE before running peer evidence")
    commit = clean_source()
    plan, build_digest = verify_hosted_build(result.parent, commit)
    run_hosted_selection(plan, result, XCODE_PEER_FILTERS)
    if clean_source() != commit or verify_hosted_build(result.parent, commit) != (plan, build_digest):
        raise ValueError("source or build receipt changed during the hosted peer run")
    report = hosted_report(result)
    complete_hosted_report(report)
    with hosted_receipt_path(result).open("x") as stream:
        json.dump({"commit": commit, "build_sha256": build_digest,
                   "result_sha256": hosted_binding((result / "Info.plist").read_bytes(), report)}, stream, sort_keys=True)


def verify_hosted(result):
    receipt = json.loads(hosted_receipt_path(result).read_text())
    commit = clean_source()
    if receipt["commit"] != commit:
        raise ValueError("hosted peer result is not for the current commit")
    if receipt.get("build_sha256") != verify_hosted_build(result.parent, commit)[1]:
        raise ValueError("hosted peer result does not match its build receipt")
    report = hosted_report(result)
    if receipt["result_sha256"] != hosted_binding((result / "Info.plist").read_bytes(), report):
        raise ValueError("hosted peer result does not match its receipt")
    return complete_hosted_report(report)


if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    if len(sys.argv) == 3 and sys.argv[1] in ("build-hosted-peers", "run-hosted-peers"):
        try:
            action = build_hosted if sys.argv[1] == "build-hosted-peers" else run_hosted
            action(Path(sys.argv[2]).absolute())
            print(f"ok {sys.argv[1]}: {sys.argv[2]}")
        except subprocess.CalledProcessError as error:
            sys.exit(error.returncode)
        except (OSError, ValueError, KeyError, TypeError) as error:
            sys.exit(f"release-fixtures: {sys.argv[1]} failed: {error}")
        sys.exit(0)
    if len(sys.argv) != 2 or not sys.argv[1]:
        sys.exit("usage: make release-fixtures SUITE=<suite>")
    sys.exit(main(sys.argv[1]))
