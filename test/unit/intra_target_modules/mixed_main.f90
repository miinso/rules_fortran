! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program mixed_main
  implicit none
  integer, external :: legacy
  if (legacy() /= 21) error stop 1
end program mixed_main
