! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program via_wrapper_main
  use wrapper
  implicit none
  if (wrapped() /= 43) error stop 1
end program via_wrapper_main
