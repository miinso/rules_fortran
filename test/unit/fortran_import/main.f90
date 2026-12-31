! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program main
  use vendor
  implicit none
  if (vendor_value() /= 42) error stop 1
end program main
