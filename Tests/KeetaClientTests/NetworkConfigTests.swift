import Testing
import KeetaClient

struct NetworkConfigTests {
    
    @Test func baseTokenDecimals() throws {
        #expect(try NetworkConfig.create(for: .test).baseTokenDecimals == 18)
        #expect(try NetworkConfig.create(for: .main).baseTokenDecimals == 18)
    }
    
    @Test func testNetworkReps() throws {
        let config = try NetworkConfig.create(for: .test)
        
        #expect(config.reps.map(\.address) == [
            "keeta_aabi4bd3f7jrt67mxcq44ozj65bh4bp2mygmrkedxggu2rxwn2ztuw3b6exivbq",
            "keeta_aabf7dz5asq2n2lrldct33x2ww65cophxp7egfiixbb7tbyat5r3kcbcez7ftpi"
        ])
        #expect(config.reps.map(\.apiUrl) == [
            "https://rep1.test.network.api.keeta.com/api",
            "https://rep2.test.network.api.keeta.com/api"
        ])
    }
    
    @Test func mainNetworkReps() throws {
        let config = try NetworkConfig.create(for: .main)
        
        #expect(config.reps.count == 4)
        #expect(config.reps.map(\.address) == [
            "keeta_aabwip6zeo2fnzfxp5hssrrqtascs2277w2zk7vqd6d3k3m4dkt2flcbca2mqki",
            "keeta_aabvmwxttv4q56gbfveighwfwp3yvitlrdfsacic3ckqc7lqelsspvmhc7oldmq",
            "keeta_aabwqf5fnta4t2v2atieis545b3rqoq6z7x5w3geugiilqlz5jdsb5og2rmxvdq",
            "keeta_aablpogflko72eusdhuuqgsto2rwcvy2m5mo5snmvrmbacz3qczwjtwpmzf5ufq"
        ])
        #expect(config.reps.last?.apiUrl == "https://rep4.main.network.api.keeta.com/api")
    }
}
