import { expect, test } from "bun:test";
import { blocksRootScan } from "../extensions-opt/no-root-scan.ts";

const BLOCKED = [
	"find / -name content.json -path '*vampire*' 2>/dev/null",
	"rtk find / -type f -name x",
	"find /mnt/d -name x",
	"cd a && find / -type f | grep v",
	"grep -r foo /",
	"fd json /mnt",
	"rg pattern /",
	"du -sh /",
	"du /mnt/d",
	"tree /",
	"ls -R /",
	"find /mnt -name x",
	"find '/mnt/c' -name x",
	"rtk du /mnt/d",
	"find /mnt/d/ -name x",
];

const ALLOWED = [
	"find . -name x",
	"find /home/seroperson/hunt-re -name x",
	"find /tmp/x -newer y",
	'echo "find / is slow"',
	"ls /",
	"ls -la /mnt/d/dawn-of-defense-unpacked-b26115406",
	"grep -r foo .",
	"grep foo /etc/hosts",
	"rg pattern /home/seroperson/hunt-re",
	"du -sh /home/seroperson/hunt-re",
	"tree /home/seroperson/hunt-re",
	"cat /etc/hostname",
	"echo find / is slow && ls /",
	"find /mnt/d/vampire-clans-unpacked-b20368547 -name '*.uasset'",
	"rg -a foo /mnt/d/dinghai-unpacked-b26137930/Content",
	"grep -R foo /mnt/c/logs",
];

test("blocks recursive walks that start at / or /mnt", () => {
	for (const command of BLOCKED) {
		expect(blocksRootScan(command), `should block: ${command}`).toBeString();
	}
});

test("allows pointed searches, cwd searches and quoted mentions", () => {
	for (const command of ALLOWED) {
		expect(blocksRootScan(command), `should allow: ${command}`).toBeUndefined();
	}
});
