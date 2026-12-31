! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program preprocessed
  implicit none
#ifdef EXPECTED_DEFINE
  continue
#else
  write (*, *) "FAIL: EXPECTED_DEFINE not set"
  stop 1
#endif
end program preprocessed
