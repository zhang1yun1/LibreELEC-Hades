// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * Host regression test for amdgpu_dm_dv_pcon_policy.h:
 * - converter & board allowlist matching (every field including firmware rev)
 * - route admission (standard DP_HDMI_CONVERTER, CH7218-style misreporting
 *   DPCD with valid branch OUI or CEC tunnel, exclusion of native DP monitors
 *   and passive DP++ adaptors)
 * - verdict state machine for dv_pcon = -1 / 0 / 1
 * - signalling gate (Standard DV only)
 * - DP 1.4 Non-Audio InfoFrame SDP packing for AVI (17B) and Dolby VSIF (31B)
 */

#include "amdgpu_dm_dv_pcon_policy.h"

#include <stdio.h>
#include <stdlib.h>

static int g_checks = 0;

#define CHECK(cond)                                                            \
	do {                                                                   \
		g_checks++;                                                    \
		if (!(cond)) {                                                 \
			fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__,          \
				__LINE__, #cond);                              \
			return 1;                                              \
		}                                                              \
	} while (0)

int main(void)
{
	static const struct amdgpu_dv_pcon_converter sample_converters[] = {
		{
			.oui = { 0x2b, 0x02, 0xf0 },
			.device_id = { 'C', 'H', '7', '2', '1', '8' },
			.hw_rev = 0x44,
			.sw_major_rev = 0x88,
			.sw_minor_rev = 0x0d,
			.seen = "Chrontel CH7218 test fixture",
		},
		{ .seen = NULL },
	};
	static const struct amdgpu_dv_pcon_board sample_boards[] = {
		{
			.vendor = "ASUSTeK",
			.board = "UM5302TA",
			.seen = "Zenbook UM5302TA test fixture",
		},
		{ NULL, NULL, NULL },
	};
	const u8 zero_oui[3] = { 0x00, 0x00, 0x00 };
	const u8 ff_oui[3] = { 0xff, 0xff, 0xff };
	const u8 ch7218_oui[3] = { 0x2b, 0x02, 0xf0 };
	const u8 ch7218_id[6] = { 'C', 'H', '7', '2', '1', '8' };

	/* 1. Candidate checks */
	CHECK(amdgpu_dv_pcon_candidate(true, true, -1, false));
	CHECK(amdgpu_dv_pcon_candidate(true, true, 1, false));
	CHECK(!amdgpu_dv_pcon_candidate(false, true, -1, false));
	CHECK(!amdgpu_dv_pcon_candidate(true, false, -1, false));
	CHECK(!amdgpu_dv_pcon_candidate(true, true, 0, false));
	CHECK(!amdgpu_dv_pcon_candidate(true, true, -1, true));

	/* 2. Converter identity matching (all 5 fields required, zero OUI rejected) */
	CHECK(amdgpu_dv_pcon_converter_in(sample_converters, ch7218_oui, ch7218_id,
					  0x44, 0x88, 0x0d) != NULL);
	CHECK(amdgpu_dv_pcon_converter_in(sample_converters, zero_oui, ch7218_id,
					  0x44, 0x88, 0x0d) == NULL);
	CHECK(amdgpu_dv_pcon_converter_in(sample_converters, ch7218_oui, ch7218_id,
					  0x45, 0x88, 0x0d) == NULL);
	CHECK(amdgpu_dv_pcon_converter_in(sample_converters, ch7218_oui, ch7218_id,
					  0x44, 0x89, 0x0d) == NULL);
	CHECK(amdgpu_dv_pcon_converter_in(sample_converters, ch7218_oui, ch7218_id,
					  0x44, 0x88, 0x0e) == NULL);

	/* 2b. Built-in allowlist entry for hardware-verified Chrontel CH7218 */
	CHECK(amdgpu_dv_pcon_converter_listed(ch7218_oui, ch7218_id,
					      0x44, 0x88, 0x0d) != NULL);
	CHECK(amdgpu_dv_pcon_converter_listed(ch7218_oui, ch7218_id,
					      0x44, 0x88, 0x0e) == NULL);
	CHECK(amdgpu_dv_pcon_converter_listed(zero_oui, ch7218_id,
					      0x44, 0x88, 0x0d) == NULL);

	/* 3. Board matching */
	CHECK(amdgpu_dv_pcon_board_in(sample_boards, "ASUSTeK COMPUTER INC.",
				      "UM5302TA") != NULL);
	CHECK(amdgpu_dv_pcon_board_in(sample_boards, "ASUSTeK COMPUTER INC.",
				      "UM5302TB") == NULL);
	CHECK(amdgpu_dv_pcon_listed(true, true, false));
	CHECK(!amdgpu_dv_pcon_listed(false, true, false));
	CHECK(amdgpu_dv_pcon_listed(false, false, true));

	/* 4. Route admission */
	/* Standard DP-to-HDMI PCON reporting DISPLAY_DONGLE_DP_HDMI_CONVERTER */
	CHECK(amdgpu_dv_pcon_route(true, false, true, true, zero_oui, false));
	/* CH7218-like PCON: dongle_type misreported as NONE, but HDMI EDID + branch OUI */
	CHECK(amdgpu_dv_pcon_route(true, false, true, false, ch7218_oui, false));
	/* Misreporting PCON with zero branch OUI, but HDMI EDID + DP CEC tunneling */
	CHECK(amdgpu_dv_pcon_route(true, false, true, false, zero_oui, true));
	/* Native DP monitor (no HDMI sink, zero branch OUI, no CEC tunnel) */
	CHECK(!amdgpu_dv_pcon_route(true, false, false, false, zero_oui, false));
	/* MST hub driving a native DP monitor (non-zero branch OUI, but not HDMI sink) */
	CHECK(!amdgpu_dv_pcon_route(true, false, false, false, ch7218_oui, false));
	/* Passive DP++ HDMI adaptor (handled by DVBRIDGE_DUAL_MODE, not PCON) */
	CHECK(!amdgpu_dv_pcon_route(true, true, true, false, zero_oui, false));
	/* Non-DP-SST link (e.g. eDP, MST, or native HDMI) */
	CHECK(!amdgpu_dv_pcon_route(false, false, true, true, ch7218_oui, true));
	/* HDMI EDID without any active PCON signature at all */
	CHECK(!amdgpu_dv_pcon_route(true, false, true, false, zero_oui, false));
	/* All-0xff DPCD branch OUI read must not be treated as a valid OUI */
	CHECK(!amdgpu_dv_pcon_route(true, false, true, false, ff_oui, false));

	/* 5. Verdict & signalling policy */
	CHECK(amdgpu_dv_pcon_verdict(-1, false, true) == AMDGPU_DV_PCON_NONE);
	CHECK(amdgpu_dv_pcon_verdict(1, false, false) == AMDGPU_DV_PCON_NONE);
	CHECK(amdgpu_dv_pcon_verdict(0, true, true) == AMDGPU_DV_PCON_NONE);
	CHECK(amdgpu_dv_pcon_verdict(-1, true, false) == AMDGPU_DV_PCON_UNLISTED);
	CHECK(amdgpu_dv_pcon_verdict(-1, true, true) == AMDGPU_DV_PCON_LISTED);
	CHECK(amdgpu_dv_pcon_verdict(1, true, false) == AMDGPU_DV_PCON_FORCED);
	CHECK(amdgpu_dv_pcon_verdict(1, true, true) == AMDGPU_DV_PCON_LISTED);

	CHECK(!amdgpu_dv_pcon_takes(AMDGPU_DV_PCON_NONE));
	CHECK(amdgpu_dv_pcon_takes(AMDGPU_DV_PCON_UNLISTED));
	CHECK(amdgpu_dv_pcon_takes(AMDGPU_DV_PCON_LISTED));
	CHECK(amdgpu_dv_pcon_takes(AMDGPU_DV_PCON_FORCED));

	CHECK(amdgpu_dv_pcon_signalling_ok(false, false, false));
	CHECK(amdgpu_dv_pcon_signalling_ok(true, false, false));
	CHECK(!amdgpu_dv_pcon_signalling_ok(false, true, false));
	CHECK(!amdgpu_dv_pcon_signalling_ok(false, false, true));
	CHECK(!amdgpu_dv_pcon_signalling_ok(true, true, false));
	CHECK(!amdgpu_dv_pcon_signalling_ok(true, false, true));

	/* 6. DP 1.4 InfoFrame SDP packing: AVI InfoFrame (17B) & Dolby VSIF (31B) */
	{
		u8 avi_hdmi[17] = {
			0x82, 0x02, 0x0d, 0x99, /* type, ver, len=13, checksum */
			0x00, 0x08, 0x08, 97,   /* RGB, full-range, VIC 97 */
			0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
		};
		u8 dv_hdmi[31] = {
			0x81, 0x01, 0x1b, 0x77, /* type, ver, len=27, checksum */
			0x46, 0xd0, 0x00, 0x02  /* Dolby OUI 00-D0-46, DV=1 LL=0 */
		};
		u8 hb[4];
		u8 sb[32];
		size_t i;

		CHECK(amdgpu_dv_pcon_sdp_pack(avi_hdmi, sizeof(avi_hdmi),
					      hb, sb, sizeof(sb)) == 0);
		CHECK(hb[0] == 0x00 && hb[1] == 0x82 &&
		      hb[2] == 0x1d && hb[3] == (0x13 << 2));
		CHECK(sb[0] == 0x02 && sb[1] == 0x0d);
		CHECK(memcmp(&sb[2], &avi_hdmi[4], 13) == 0);
		for (i = 15; i < sizeof(sb); i++)
			CHECK(sb[i] == 0x00);

		memset(sb, 0xff, sizeof(sb));
		CHECK(amdgpu_dv_pcon_sdp_pack(dv_hdmi, sizeof(dv_hdmi),
					      hb, sb, sizeof(sb)) == 0);
		CHECK(hb[0] == 0x00 && hb[1] == 0x81 &&
		      hb[2] == 0x1d && hb[3] == (0x13 << 2));
		CHECK(sb[0] == 0x01 && sb[1] == 0x1b);
		CHECK(sb[2] == 0x46 && sb[3] == 0xd0 &&
		      sb[4] == 0x00 && sb[5] == 0x02);
		for (i = 6; i < sizeof(sb); i++)
			CHECK(sb[i] == 0x00);

		/* Reject mismatched length or oversized payload */
		dv_hdmi[2] = 26;
		CHECK(amdgpu_dv_pcon_sdp_pack(dv_hdmi, sizeof(dv_hdmi),
					      hb, sb, sizeof(sb)) == -EINVAL);
		dv_hdmi[2] = 27;
		CHECK(amdgpu_dv_pcon_sdp_pack(dv_hdmi, sizeof(dv_hdmi),
					      hb, sb, 29) == -EINVAL);
	}

	printf("amdgpu_dv_pcon_policy_test: %d checks PASSED\n", g_checks);
	return 0;
}
