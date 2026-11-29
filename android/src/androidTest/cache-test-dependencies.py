"""Copy exact cached Android test dependencies into a local Maven repository, offline."""
import argparse
from collections import deque
from pathlib import Path
import re
import shutil
import xml.etree.ElementTree as ET


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True, type=Path)
    parser.add_argument("--cache", type=Path, default=Path.home() / ".gradle/caches/modules-2/files-2.1")
    args = parser.parse_args()
    repository = args.repository.resolve()
    namespace = {"m": "http://maven.apache.org/POM/4.0.0"}
    loaded = {}
    pending = deque([("androidx.test.ext", "junit", "1.1.5"), ("androidx.test", "runner", "1.5.2")])

    def value(node, name):
        return node.findtext(f"m:{name}", default="", namespaces=namespace).strip()

    def resolve(text, properties):
        for _ in range(10):
            expanded = re.sub(r"\$\{([^}]+)\}", lambda match: properties.get(match[1], match[0]), text)
            if expanded == text:
                break
            text = expanded
        if "${" in text:
            raise ValueError(f"Cannot resolve cached POM property: {text}")
        if text.startswith("[") and text.endswith("]") and "," not in text:
            return text[1:-1]
        if any(character in text for character in "[],()"):
            raise ValueError(f"A fixed cached dependency version is required: {text}")
        return text

    def copy_module(coordinate):
        if coordinate in loaded:
            return loaded[coordinate]
        group, artifact, version = coordinate
        cached = args.cache / group / artifact / version
        poms = list(cached.glob(f"*/{artifact}-{version}.pom"))
        if not poms:
            raise FileNotFoundError(f"Cached POM missing: {group}:{artifact}:{version}")
        root = ET.parse(poms[0]).getroot()
        parent = root.find("m:parent", namespace)
        properties, managed = {}, {}
        if parent is not None:
            inherited = copy_module(tuple(value(parent, name) for name in ("groupId", "artifactId", "version")))
            properties.update(inherited[0])
            managed.update(inherited[1])
        properties.update({"project.groupId": group, "project.artifactId": artifact, "project.version": version,
                           "pom.groupId": group, "pom.artifactId": artifact, "pom.version": version})
        local_properties = root.find("m:properties", namespace)
        if local_properties is not None:
            properties.update({item.tag.split("}")[-1]: (item.text or "").strip() for item in local_properties})
        target = repository / group.replace(".", "/") / artifact / version
        target.mkdir(parents=True, exist_ok=True)
        for source in cached.glob("*/*"):
            if source.is_file() and source.suffix in {".pom", ".aar", ".jar", ".module"}:
                destination = target / source.name
                if destination.exists() and destination.read_bytes() != source.read_bytes():
                    raise ValueError(f"Different cached artifacts have the same Maven path: {destination}")
                shutil.copy2(source, destination)
        loaded[coordinate] = (properties, managed)
        for dependency in root.findall("m:dependencyManagement/m:dependencies/m:dependency", namespace):
            dep_group = resolve(value(dependency, "groupId"), properties)
            dep_artifact = resolve(value(dependency, "artifactId"), properties)
            dep_version = resolve(value(dependency, "version"), properties)
            if value(dependency, "scope") == "import":
                managed.update(copy_module((dep_group, dep_artifact, dep_version))[1])
            else:
                managed[(dep_group, dep_artifact)] = dep_version
        for dependency in root.findall("m:dependencies/m:dependency", namespace):
            if value(dependency, "scope") in {"test", "provided", "system"} or value(dependency, "optional") == "true":
                continue
            dep_group = resolve(value(dependency, "groupId"), properties)
            dep_artifact = resolve(value(dependency, "artifactId"), properties)
            dep_version = value(dependency, "version") or managed.get((dep_group, dep_artifact), "")
            if not dep_version:
                raise ValueError(f"Cached POM has no managed version: {dep_group}:{dep_artifact}")
            pending.append((dep_group, dep_artifact, resolve(dep_version, properties)))
        print(f"{group}:{artifact}:{version}")
        return properties, managed

    while pending:
        coordinate = pending.popleft()
        try:
            copy_module(coordinate)
        except FileNotFoundError as error:
            # Gradle may select a higher version through the original POM graph.
            # Never invent a replacement version or rewrite dependency declarations.
            print(f"Unavailable in cache (left to Gradle resolution): {error}")
    print(f"Copied {len(loaded)} cached modules to {repository}")


if __name__ == "__main__":
    main()
