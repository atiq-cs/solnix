/*
 * SPDX-License-Identifier: BSD-3-Clause
 *
 * Copyright 2026 The solnix authors.
 *
 * sof_abi.h -- include the vendored SOF IPC3 ABI headers (include/, SOF
 * stable-v2.2, BSD-3) in a build that has no SOF tree around them: select
 * IPC major 3, supply the BIT() macro they use, and name the process
 * component types, whose enum lives in the host-side copy of topology.h
 * rather than in SOF's.
 */
#ifndef	_SOF_ABI_H
#define	_SOF_ABI_H

#define	CONFIG_IPC_MAJOR_3	1
#ifndef	BIT
#define	BIT(b)			(1UL << (b))
#endif

#include <ipc/header.h>
#include <ipc/topology.h>
#include <ipc/dai.h>
#include <ipc/stream.h>
#include <ipc/control.h>
#include <ipc/info.h>
#include <kernel/abi.h>
#include <kernel/header.h>

/* enum sof_ipc_process_type (SOF ABI 3.23) */
#define	SOF_PROCESS_NONE	0
#define	SOF_PROCESS_EQFIR	1
#define	SOF_PROCESS_EQIIR	2

#endif	/* _SOF_ABI_H */
