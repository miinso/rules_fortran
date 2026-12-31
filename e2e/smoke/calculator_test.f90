! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

program calculator_test
  use calculator, only: answer
  implicit none

  if (answer() /= 42) then
    write (*, *) "FAIL: expected 42, got", answer()
    stop 1
  end if
end program calculator_test
