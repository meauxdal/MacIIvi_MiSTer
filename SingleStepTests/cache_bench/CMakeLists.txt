cmake_minimum_required(VERSION 3.10)
project(CacheTest C CXX)
add_application(CacheTest CONSOLE app.c cache.r CREATOR CchT)
target_compile_options(CacheTest PRIVATE -m68020 -O2 -Wall -Wextra)
