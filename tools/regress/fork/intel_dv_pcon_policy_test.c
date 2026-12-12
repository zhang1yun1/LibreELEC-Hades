// SPDX-License-Identifier: GPL-2.0-or-later
/*
 * Host regression test for intel_dv_pcon_policy.h (with z-fork-02 route
 * admission extension):
 * - route admission (standard DP_DS_PORT_TYPE_HDMI, misreporting active PCONs
 *   with valid branch OUI or DP CEC tunneling, rejection of native DP monitors,
 *   FRL links, and HDMI EDID without active converter signatures)
 * - converter & board allowlist matching
 * - verdict state machine and signalling gate
 */

#include "intel_dv_pcon_policy.h"

#include <stdio.h>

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
	static const struct intel_dv_pcon_converter sample_converters[] = {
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
	const u8 zero_oui[3] = { 0x00, 0x00, 0x00 };
	const u8 ff_oui[3] = { 0xff, 0xff, 0xff };
	const u8 ch7218_oui[3] = { 0x2b, 0x02, 0xf0 };
	const u8 ch7218_id[6] = { 'C', 'H', '7', '2', '1', '8' };

	/* 1. Route admission (TMDS DP-to-HDMI PCON & misreporting PCONs) */
	/* Standard DPCD branch device of HDMI type */
	CHECK(intel_dv_pcon_route_admit(true, true, false, zero_oui, false));
	/* CH7218-like PCON: std_branch_hdmi=false, HDMI EDID + branch OUI */
	CHECK(intel_dv_pcon_route_admit(false, true, false, ch7218_oui, false));
	/* Misreporting PCON with zero branch OUI, but HDMI EDID + CEC tunnel */
	CHECK(intel_dv_pcon_route_admit(false, true, false, zero_oui, true));
	/* FRL link must be rejected even with branch OUI / std HDMI */
	CHECK(!intel_dv_pcon_route_admit(true, true, true, ch7218_oui, true));
	/* Non-HDMI / native DP monitor must be rejected even with branch OUI */
	CHECK(!intel_dv_pcon_route_admit(false, false, false, ch7218_oui, true));
	/* HDMI EDID without standard HDMI branch, branch OUI, or CEC tunnel */
	CHECK(!intel_dv_pcon_route_admit(false, true, false, zero_oui, false));
	/* All-0xff DPCD branch OUI read must not be treated as a valid OUI */
	CHECK(!intel_dv_pcon_route_admit(false, true, false, ff_oui, false));

	/* 2. Converter allowlist matching (all 5 fields required, zero OUI rejected) */
	CHECK(intel_dv_pcon_converter_in(sample_converters, ch7218_oui, ch7218_id,
					 0x44, 0x88, 0x0d) != NULL);
	CHECK(intel_dv_pcon_converter_listed(ch7218_oui, ch7218_id,
					     0x44, 0x88, 0x0d) != NULL);
	CHECK(intel_dv_pcon_converter_listed(ch7218_oui, ch7218_id,
					     0x44, 0x88, 0x0e) == NULL);
	CHECK(intel_dv_pcon_converter_in(sample_converters, zero_oui, ch7218_id,
					 0x44, 0x88, 0x0d) == NULL);
	CHECK(intel_dv_pcon_converter_in(sample_converters, ch7218_oui, ch7218_id,
					 0x44, 0x88, 0x0e) == NULL);

	/* 3. Board & listed helper */
	CHECK(intel_dv_pcon_board_listed("Intel Corporation", "CM11EBV58W") != NULL);
	CHECK(intel_dv_pcon_board_listed("Intel Corporation", "OTHER") == NULL);
	CHECK(intel_dv_pcon_listed(true, true, false));
	CHECK(!intel_dv_pcon_listed(false, true, false));
	CHECK(intel_dv_pcon_listed(false, false, true));

	/* 4. Verdict & signalling gate */
	CHECK(intel_dv_pcon_verdict(-1, false, true) == INTEL_DV_PCON_NONE);
	CHECK(intel_dv_pcon_verdict(0, true, true) == INTEL_DV_PCON_NONE);
	CHECK(intel_dv_pcon_verdict(-1, true, false) == INTEL_DV_PCON_UNLISTED);
	CHECK(intel_dv_pcon_verdict(-1, true, true) == INTEL_DV_PCON_LISTED);
	CHECK(intel_dv_pcon_verdict(1, true, false) == INTEL_DV_PCON_FORCED);
	CHECK(intel_dv_pcon_takes(INTEL_DV_PCON_UNLISTED));
	CHECK(!intel_dv_pcon_takes(INTEL_DV_PCON_NONE));
	CHECK(intel_dv_pcon_signalling_ok(false, false));
	CHECK(intel_dv_pcon_signalling_ok(true, false));
	CHECK(!intel_dv_pcon_signalling_ok(false, true));
	CHECK(!intel_dv_pcon_signalling_ok(true, true));

	printf("intel_dv_pcon_policy_test: %d checks PASSED\n", g_checks);
	return 0;
}
