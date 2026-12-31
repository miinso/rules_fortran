! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

module uses_generated
  implicit none
  include 'params.h'
contains
  integer function answer()
    answer = generated_n
  end function answer
end module uses_generated
