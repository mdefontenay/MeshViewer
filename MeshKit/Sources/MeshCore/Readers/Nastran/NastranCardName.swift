/// Card names as `NastranName.raw` constants (8 upper-case bytes, little-endian): a switch on
/// them costs a few integer compares and, unlike a shared dictionary, no reference counting that
/// every parsing thread would contend on (Lessons §2). Generated from the names; keep them in sync.
enum NastranCardName {
    static let grid: UInt64 = 0x44495247 // GRID
    static let grdset: UInt64 = 0x544553445247 // GRDSET
    static let mat1: UInt64 = 0x3154414D // MAT1
    static let mat: UInt64 = 0x54414D // MAT
    static let cord1r: UInt64 = 0x523144524F43 // CORD1R
    static let cord1c: UInt64 = 0x433144524F43 // CORD1C
    static let cord1s: UInt64 = 0x533144524F43 // CORD1S
    static let cord2r: UInt64 = 0x523244524F43 // CORD2R
    static let cord2c: UInt64 = 0x433244524F43 // CORD2C
    static let cord2s: UInt64 = 0x533244524F43 // CORD2S
    static let pshell: UInt64 = 0x4C4C45485350 // PSHELL
    static let psolid: UInt64 = 0x44494C4F5350 // PSOLID
    static let pbar: UInt64 = 0x52414250 // PBAR
    static let pbarl: UInt64 = 0x4C52414250 // PBARL
    static let pbeam: UInt64 = 0x4D41454250 // PBEAM
    static let pbeaml: UInt64 = 0x4C4D41454250 // PBEAML
    static let prod: UInt64 = 0x444F5250 // PROD
    static let ptube: UInt64 = 0x4542555450 // PTUBE
    static let pshear: UInt64 = 0x524145485350 // PSHEAR
    static let pcomp: UInt64 = 0x504D4F4350 // PCOMP
    static let pcompg: UInt64 = 0x47504D4F4350 // PCOMPG
    static let pbush: UInt64 = 0x4853554250 // PBUSH
    static let pelas: UInt64 = 0x53414C4550 // PELAS
    static let plsolid: UInt64 = 0x44494C4F534C50 // PLSOLID
    static let pbend: UInt64 = 0x444E454250 // PBEND
    static let ctria3: UInt64 = 0x334149525443 // CTRIA3
    static let ctria6: UInt64 = 0x364149525443 // CTRIA6
    static let cquad4: UInt64 = 0x344441555143 // CQUAD4
    static let cquad8: UInt64 = 0x384441555143 // CQUAD8
    static let ctetra: UInt64 = 0x415254455443 // CTETRA
    static let cpyram: UInt64 = 0x4D4152595043 // CPYRAM
    static let cpenta: UInt64 = 0x41544E455043 // CPENTA
    static let chexa: UInt64 = 0x4158454843 // CHEXA
    static let cbar: UInt64 = 0x52414243 // CBAR
    static let cbeam: UInt64 = 0x4D41454243 // CBEAM
    static let crod: UInt64 = 0x444F5243 // CROD
    static let conrod: UInt64 = 0x444F524E4F43 // CONROD
    static let cbush: UInt64 = 0x4853554243 // CBUSH
    static let celas1: UInt64 = 0x3153414C4543 // CELAS1
    static let celas2: UInt64 = 0x3253414C4543 // CELAS2
    static let rbe2: UInt64 = 0x32454252 // RBE2
    static let rbe3: UInt64 = 0x33454252 // RBE3
    static let mpc: UInt64 = 0x43504D // MPC
    static let conm2: UInt64 = 0x324D4E4F43 // CONM2
    static let include: UInt64 = 0x4544554C434E49 // INCLUDE
    static let enddata: UInt64 = 0x41544144444E45 // ENDDATA
    static let begin: UInt64 = 0x4E49474542 // BEGIN
}
