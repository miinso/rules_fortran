! Copyright 2025-2026 Minseo Park and contributors
! SPDX-License-Identifier: Apache-2.0

! nothing here defines `answer`: a linkopt makes it another name of `given_answer`
program linked_by_option
  implicit none
  external :: answer
  integer :: n
  n = 0
  call answer(n)
  if (n /= 42) error stop "answer is not given_answer"
end program linked_by_option

subroutine given_answer(n)
  implicit none
  integer, intent(out) :: n
  n = 42
end subroutine given_answer
