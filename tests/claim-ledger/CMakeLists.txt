cmake_minimum_required(VERSION 3.21)
project(blockchain_ui_claim_ledger_test LANGUAGES CXX)

# ClaimLedger's totals, without Basecamp.
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
find_package(Qt6 REQUIRED COMPONENTS Core)

set(SRC ${CMAKE_CURRENT_SOURCE_DIR}/../../src)
add_executable(claim_ledger_test claim_ledger_test.cpp ${SRC}/ClaimLedger.cpp)
target_include_directories(claim_ledger_test PRIVATE ${SRC})
target_compile_options(claim_ledger_test PRIVATE -Wall -Wextra -Werror)
target_link_libraries(claim_ledger_test PRIVATE Qt6::Core)
