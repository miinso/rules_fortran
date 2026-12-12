module user
#ifdef __GFORTRAN__
  use kinds_gnu, only: wp
#else
  use kinds_other, only: wp
#endif
  implicit none
  real(wp) :: x = 0
end module user
