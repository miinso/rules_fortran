#ifdef PLAIN
module backend
  implicit none
  integer :: kind_of = 1
end module backend
#else
subroutine a_plain_is_off
end subroutine a_plain_is_off
#endif
