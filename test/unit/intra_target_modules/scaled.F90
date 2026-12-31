! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! preprocessed, and uses a sibling module
module scaled
  use types
  implicit none
#ifdef SCALE
  integer, parameter :: scaled_base = base * SCALE
#else
  integer, parameter :: scaled_base = -1
#endif
end module scaled
