#define AT_LEAST(x) (VERSION >= x)
#if !AT_LEAST(3)
module gate
  implicit none
end module gate
#endif
