! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! reads a table that lives in c code
program table_main
  use iso_c_binding
  implicit none
  interface
    function table_entry(i) bind(C, name="table_entry") result(r)
      import :: c_int
      integer(c_int), value :: i
      integer(c_int) :: r
    end function table_entry
  end interface
  if (table_entry(2_c_int) /= 5) error stop 1
end program table_main
