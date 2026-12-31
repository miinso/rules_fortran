! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

module balance
  use entries, only: expense, income
  implicit none
contains
  integer function total()
    total = income - expense
  end function total
end module balance
