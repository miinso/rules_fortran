! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program balance_test
  use balance, only: total
  implicit none
  if (total() /= 42) error stop "wrong balance"
end program balance_test
