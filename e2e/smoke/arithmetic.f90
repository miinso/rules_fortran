! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

module arithmetic
  implicit none
  private

  public :: add

contains

  pure integer function add(a, b) result(value)
    integer, intent(in) :: a
    integer, intent(in) :: b

    value = a + b
  end function add

end module arithmetic
