cmake_minimum_required(VERSION 3.21)
project(blockchain_ui_intents_test LANGUAGES CXX)

# BlockchainIntents on its own, against a fake intents_module (fake_port.h): every delivery,
# answer, ask, close and restart, with no Basecamp and no node.
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
find_package(Qt6 REQUIRED COMPONENTS Core Test)

set(SRC ${CMAKE_CURRENT_SOURCE_DIR}/../../src)
add_executable(intents_test
    intents_test.cpp
    fake_port.h
    ${SRC}/BlockchainIntents.h
    ${SRC}/BlockchainIntents.cpp
    ${SRC}/LezTarget.cpp)
target_include_directories(intents_test PRIVATE ${SRC})
target_compile_options(intents_test PRIVATE -Wall -Wextra -Werror)
target_link_libraries(intents_test PRIVATE Qt6::Core Qt6::Test)
