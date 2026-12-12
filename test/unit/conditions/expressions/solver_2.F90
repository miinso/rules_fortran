#if defined(A) && !defined(B)
#elif VERSION >= 3
module solver
  integer, parameter :: kind_of_solver = 2
end module solver
#else
module solver
  integer, parameter :: kind_of_solver = 3
end module solver
#endif
