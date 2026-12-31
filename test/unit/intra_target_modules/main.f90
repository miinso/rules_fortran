! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program main
  use solver
  implicit none
  if (solve() /= 8) error stop 1
end program main
