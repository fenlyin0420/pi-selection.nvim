import os


def load(path):
    with open(path) as handle:
        return handle.read()


def main():
    print(load("readme.md"))


if __name__ == "__main__":
    main()
