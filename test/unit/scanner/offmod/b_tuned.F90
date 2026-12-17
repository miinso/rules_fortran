#ifndef PLAIN
module backend
  implicit none
  integer :: kind_of = 2
end module backend
#else
subroutine b_tuned_is_off
end subroutine b_tuned_is_off
#endif
